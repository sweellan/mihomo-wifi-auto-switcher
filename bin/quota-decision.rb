#!/usr/bin/env ruby

require "digest"
require "date"
require "json"
require "fileutils"
require "time"
require "yaml"

app_data_dir, config_path, current_provider_id, now_epoch = ARGV
abort "usage: quota-decision.rb APP_DATA_DIR CONFIG [CURRENT_PROVIDER_ID] [NOW_EPOCH]" unless config_path

config = JSON.parse(File.read(config_path))
profiles_path = File.join(app_data_dir, "profiles.yaml")
profiles_config = if YAML.respond_to?(:unsafe_load_file)
  YAML.unsafe_load_file(profiles_path)
else
  YAML.load_file(profiles_path)
end
fallbacks = Array(config.dig("profiles", "fallbacks"))
abort "error=fallback_profiles_required" if fallbacks.empty?
balance = config.fetch("balance")
abort "error=unsupported_balance_metric" unless balance.fetch("metric") == "remaining"
reset_aware = balance.fetch("reset_aware", {})
reset_aware_enabled = reset_aware.fetch("enabled", false) == true

effective_now_epoch = now_epoch.to_s.empty? ? ENV["MIHOMO_WIFI_SWITCHER_NOW_EPOCH"].to_s : now_epoch.to_s
now = effective_now_epoch.match?(/\A[0-9]+\z/) ? Time.at(effective_now_epoch.to_i) : Time.now
gib = 1024.0**3
deadband_bytes = balance.fetch("deadband_gib").to_f * gib
reserve_bytes = balance.fetch("emergency_reserve_gib").to_f * gib
stale_after_seconds = balance.fetch("quota_stale_after_seconds").to_i
deadband_reference_days = reset_aware.fetch("deadband_reference_days", 7).to_f
minimum_days_until_reset = reset_aware.fetch("minimum_days_until_reset", 0.25).to_f
drop_detection_bytes = reset_aware.fetch("usage_drop_detection_gib", 5).to_f * gib
post_reset_low_watermark_bytes = reset_aware.fetch("post_reset_low_watermark_gib", 15).to_f * gib
state_path = ENV["MIHOMO_WIFI_SWITCHER_QUOTA_CYCLE_STATE_FILE"].to_s
state_path = File.join(app_data_dir, "mihomo-wifi-auto-switcher", "quota-cycle-state.json") if state_path.empty?

def parse_time(value)
  Time.iso8601(value.to_s)
rescue ArgumentError
  nil
end

def add_months(time, months)
  month_index = time.year * 12 + (time.month - 1) + months
  year = month_index / 12
  month = month_index % 12 + 1
  max_day = Date.new(year, month, -1).day
  Time.new(year, month, [time.day, max_day].min, time.hour, time.min, time.sec, time.utc_offset)
end

def roll_after(time, now, months)
  candidate = time
  candidate = add_months(candidate, months) while candidate <= now
  candidate
end

def atomic_json_write(path, payload)
  FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
  temporary = "#{path}.tmp.#{$$}"
  File.open(temporary, "w", 0o600) do |file|
    file.write(JSON.generate(payload))
    file.write("\n")
  end
  File.rename(temporary, path)
  File.chmod(0o600, path)
end

FileUtils.mkdir_p(File.dirname(state_path), mode: 0o700)
lock_path = "#{state_path}.lock"
lock_file = File.open(lock_path, File::RDWR | File::CREAT, 0o600)
lock_file.flock(File::LOCK_EX)
cycle_state = if File.file?(state_path)
  begin
    JSON.parse(File.read(state_path))
  rescue JSON::ParserError
    {}
  end
else
  {}
end
cycle_state_providers = cycle_state["providers"].is_a?(Hash) ? cycle_state["providers"] : {}
next_cycle_state_providers = Marshal.load(Marshal.dump(cycle_state_providers))

items_by_name = Array(profiles_config["items"]).each_with_object({}) do |item, index|
  next unless item.is_a?(Hash) && item["type"] == "remote"
  index[item["name"].to_s] = item
end

entries = fallbacks.map do |fallback|
  id = fallback.fetch("id")
  profile_name = fallback.fetch("name")
  item = items_by_name[profile_name]
  profile_path = item && File.join(app_data_dir, "profiles", item["file"].to_s)
  extra = item && item["extra"].is_a?(Hash) ? item["extra"] : {}
  upload = extra["upload"].is_a?(Numeric) ? extra["upload"].to_i : nil
  download = extra["download"].is_a?(Numeric) ? extra["download"].to_i : nil
  total = extra["total"].is_a?(Numeric) ? extra["total"].to_i : nil
  used = upload && download ? upload + download : nil
  remaining = used && total ? [total - used, 0].max : nil
  updated_epoch = item && item["updated"].is_a?(Numeric) ? item["updated"].to_i : nil
  updated_at = updated_epoch && updated_epoch.positive? ? Time.at(updated_epoch) : nil
  age_seconds = updated_at ? now.to_i - updated_at.to_i : nil
  fresh = !age_seconds.nil? && age_seconds >= -300 && age_seconds <= stale_after_seconds
  expire_epoch = extra["expire"].is_a?(Numeric) ? extra["expire"].to_i : nil
  expires_at = expire_epoch && expire_epoch.positive? ? Time.at(expire_epoch) : nil
  expired = expires_at ? expires_at <= now : false
  quota_known = !total.nil? && total.positive? && !used.nil? && !remaining.nil?
  profile_present = !item.nil? && profile_path && File.file?(profile_path)
  normal_eligible = profile_present && quota_known && fresh && !expired && remaining >= reserve_bytes
  emergency_eligible = profile_present && !expired && (!quota_known || remaining.positive?)

  cycle_config = fallback["quota_cycle"].is_a?(Hash) ? fallback["quota_cycle"] : {}
  configured_anchor_text = cycle_config["next_reset_at"].to_s
  configured_anchor = parse_time(configured_anchor_text)
  period_months = [cycle_config.fetch("period_months", 1).to_i, 1].max
  provider_cycle_state = next_cycle_state_providers[id].is_a?(Hash) ? next_cycle_state_providers[id] : {}
  if provider_cycle_state["configured_anchor"] != configured_anchor_text
    provider_cycle_state = {
      "configured_anchor" => configured_anchor_text,
      "source" => configured_anchor ? cycle_config.fetch("source", "operator_anchor") : "unknown"
    }
  end

  previous_used = provider_cycle_state["last_used_bytes"]
  previous_updated_epoch = provider_cycle_state["last_profile_updated_epoch"]
  usage_drop_detected = false
  if reset_aware_enabled && used && updated_epoch && previous_used.is_a?(Numeric) && previous_updated_epoch.is_a?(Numeric) && updated_epoch > previous_updated_epoch
    drop_bytes = previous_used.to_i - used.to_i
    large_relative_drop = previous_used.to_i.positive? && used.to_f <= previous_used.to_f * 0.35
    usage_drop_detected = drop_bytes >= drop_detection_bytes && (used <= post_reset_low_watermark_bytes || large_relative_drop)
  end

  if usage_drop_detected
    observed = Time.new(updated_at.year, updated_at.month, updated_at.day, 0, 0, 0, updated_at.utc_offset)
    provider_cycle_state["last_observed_reset_at"] = observed.iso8601
    provider_cycle_state["inferred_next_reset_at"] = add_months(observed, period_months).iso8601
    provider_cycle_state["source"] = "usage_drop_observed"
    provider_cycle_state["confidence"] = "bounded_to_refresh_date"
  end

  inferred_next = parse_time(provider_cycle_state["inferred_next_reset_at"])
  cycle_source = provider_cycle_state["source"].to_s
  effective_next = inferred_next || configured_anchor
  if effective_next
    rolled_next = roll_after(effective_next, now, period_months)
    if rolled_next != effective_next
      provider_cycle_state["inferred_next_reset_at"] = rolled_next.iso8601
      cycle_source = cycle_source.start_with?("usage_drop_observed") ? "usage_drop_observed_projected" : "configured_anchor_projected"
      provider_cycle_state["source"] = cycle_source
    end
    effective_next = rolled_next
  end

  if updated_epoch && (!previous_updated_epoch.is_a?(Numeric) || updated_epoch >= previous_updated_epoch)
    provider_cycle_state["last_profile_updated_epoch"] = updated_epoch
    provider_cycle_state["last_used_bytes"] = used
    provider_cycle_state["last_total_bytes"] = total
  end
  provider_cycle_state["period_months"] = period_months
  provider_cycle_state["timezone"] = cycle_config.fetch("timezone", "UTC")
  next_cycle_state_providers[id] = provider_cycle_state

  seconds_until_reset = effective_next ? [effective_next.to_f - now.to_f, 0.0].max : nil
  days_until_reset = seconds_until_reset && seconds_until_reset / 86_400.0
  excess_above_reserve = remaining && [remaining - reserve_bytes, 0.0].max
  pressure_gib_per_day = if excess_above_reserve && days_until_reset
    (excess_above_reserve / gib) / [days_until_reset, minimum_days_until_reset].max
  end

  reason = if !profile_present
    "profile_unavailable"
  elsif expired
    "expired"
  elsif !quota_known
    "quota_unknown"
  elsif !fresh
    "quota_stale"
  elsif remaining < reserve_bytes
    "below_emergency_reserve"
  else
    "eligible"
  end

  {
    "id" => id,
    "profile" => profile_name,
    "uid" => item && item["uid"],
    "profile_present" => !!profile_present,
    "groups" => fallback.fetch("groups"),
    "quota" => {
      "known" => quota_known,
      "fresh" => fresh,
      "age_seconds" => age_seconds,
      "updated_at" => updated_at&.iso8601,
      "upload_bytes" => upload,
      "download_bytes" => download,
      "used_bytes" => used,
      "total_bytes" => total,
      "remaining_bytes" => remaining,
      "used_gib" => used && (used / gib).round(2),
      "total_gib" => total && (total / gib).round(2),
      "remaining_gib" => remaining && (remaining / gib).round(2),
      "expires_at" => expires_at&.iso8601,
      "expired" => expired
    },
    "quota_cycle" => {
      "known" => !effective_next.nil?,
      "configured_anchor" => configured_anchor&.iso8601,
      "next_reset_at" => effective_next&.iso8601,
      "days_until_reset" => days_until_reset && days_until_reset.round(3),
      "source" => cycle_source.empty? ? "unknown" : cycle_source,
      "confidence" => provider_cycle_state["confidence"] || (configured_anchor ? "operator_provided_date_time_assumed" : "unknown"),
      "last_observed_reset_at" => provider_cycle_state["last_observed_reset_at"],
      "usage_drop_detected" => usage_drop_detected,
      "auto_detection_enabled" => reset_aware_enabled
    },
    "balance" => {
      "excess_above_reserve_gib" => excess_above_reserve && (excess_above_reserve / gib).round(3),
      "reset_pressure_gib_per_day" => pressure_gib_per_day && pressure_gib_per_day.round(4)
    },
    "normal_eligible" => normal_eligible,
    "emergency_eligible" => emergency_eligible,
    "eligibility_reason" => reason,
    "profile_path" => profile_path
  }
end

if next_cycle_state_providers != cycle_state_providers
  atomic_json_write(state_path, {
    "schema" => "mihomo-wifi-auto-switcher/quota-cycle-state/v1",
    "updated_at" => now.iso8601,
    "providers" => next_cycle_state_providers
  })
end
lock_file.flock(File::LOCK_UN)
lock_file.close

normal = entries.select { |entry| entry["normal_eligible"] }
emergency = entries.select { |entry| entry["emergency_eligible"] }
current = entries.find { |entry| entry["id"] == current_provider_id }
preferred = nil
decision_reason = nil
reset_aware_applied = false

if normal.empty?
  preferred = current if current && current["emergency_eligible"]
  preferred ||= emergency.max_by do |entry|
    [entry.dig("quota", "known") ? 1 : 0, entry.dig("quota", "remaining_bytes") || -1]
  end
  decision_reason = preferred ? "emergency_only" : "no_eligible_provider"
elsif normal.length == 1
  preferred = normal.first
  decision_reason = "only_normal_eligible_provider"
else
  reset_aware_applied = reset_aware_enabled &&
    normal.all? { |entry| entry.dig("quota_cycle", "known") && !entry.dig("balance", "reset_pressure_gib_per_day").nil? } &&
    normal.any? { |entry| entry.dig("quota_cycle", "days_until_reset").to_f <= deadband_reference_days }
  most_remaining = if reset_aware_applied
    normal.max_by { |entry| entry.dig("balance", "reset_pressure_gib_per_day") || -1 }
  else
    normal.max_by { |entry| entry.dig("quota", "remaining_bytes") || -1 }
  end
  if current && current["normal_eligible"]
    if reset_aware_applied
      minimum_cycle_days = normal.map { |entry| entry.dig("quota_cycle", "days_until_reset").to_f }.min
      pressure_deadband = balance.fetch("deadband_gib").to_f / [minimum_cycle_days, minimum_days_until_reset].max
      gap = most_remaining.dig("balance", "reset_pressure_gib_per_day").to_f - current.dig("balance", "reset_pressure_gib_per_day").to_f
    else
      pressure_deadband = nil
      gap = most_remaining.dig("quota", "remaining_bytes").to_i - current.dig("quota", "remaining_bytes").to_i
    end
    if gap <= (reset_aware_applied ? pressure_deadband : deadband_bytes)
      preferred = current
      decision_reason = reset_aware_applied ? "current_within_reset_pressure_deadband" : "current_within_deadband"
    else
      preferred = most_remaining
      decision_reason = reset_aware_applied ? "higher_reset_pressure_outside_deadband" : "higher_remaining_outside_deadband"
    end
  else
    preferred = most_remaining
    decision_reason = "current_not_normal_eligible"
  end
end

ordered = []
ordered << preferred if preferred
normal.sort_by do |entry|
  if reset_aware_applied
    -(entry.dig("balance", "reset_pressure_gib_per_day") || -1)
  else
    -(entry.dig("quota", "remaining_bytes") || -1)
  end
end.each do |entry|
  ordered << entry unless ordered.include?(entry)
end
emergency.sort_by do |entry|
  [entry["id"] == current_provider_id ? 0 : 1, -(entry.dig("quota", "remaining_bytes") || -1)]
end.each do |entry|
  ordered << entry unless ordered.include?(entry)
end

primary_name = config.dig("profiles", "primary", "name")
node_signature_parts = [Digest::SHA256.file(config_path).hexdigest]
primary_item = items_by_name[primary_name]
([primary_item] + fallbacks.map { |fallback| items_by_name[fallback.fetch("name")] }).compact.each do |item|
  path = File.join(app_data_dir, "profiles", item["file"].to_s)
  node_signature_parts << [item["uid"], item["file"], File.file?(path) ? Digest::SHA256.file(path).hexdigest : nil]
end
quota_signature_parts = entries.map do |entry|
  [entry["id"], entry.dig("quota", "updated_at"), entry.dig("quota", "used_bytes"),
   entry.dig("quota", "total_bytes"), entry.dig("quota", "expires_at"),
   entry.dig("quota_cycle", "next_reset_at"), entry.dig("quota_cycle", "source")]
end

sanitized_entries = entries.map { |entry| entry.reject { |key, _value| key == "profile_path" } }
puts JSON.generate(
  "schema" => "mihomo-wifi-auto-switcher/quota-decision/v2",
  "timestamp" => now.iso8601,
  "metric" => balance.fetch("metric"),
  "deadband_gib" => balance.fetch("deadband_gib").to_f,
  "emergency_reserve_gib" => balance.fetch("emergency_reserve_gib").to_f,
  "quota_stale_after_seconds" => stale_after_seconds,
  "reset_aware_enabled" => reset_aware_enabled,
  "reset_aware_applied" => reset_aware_applied,
  "decision_basis" => reset_aware_applied ? "reset_pressure" : "remaining",
  "reset_deadband_reference_days" => deadband_reference_days,
  "current_provider_id" => current_provider_id.to_s,
  "preferred_provider_id" => preferred && preferred["id"],
  "decision_reason" => decision_reason,
  "provider_order" => ordered.map { |entry| entry["id"] },
  "providers" => sanitized_entries,
  "quota_signature" => Digest::SHA256.hexdigest(JSON.generate(quota_signature_parts)),
  "node_signature" => Digest::SHA256.hexdigest(JSON.generate(node_signature_parts))
)
