#!/usr/bin/env ruby

require "digest"
require "json"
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

effective_now_epoch = now_epoch.to_s.empty? ? ENV["MIHOMO_WIFI_SWITCHER_NOW_EPOCH"].to_s : now_epoch.to_s
now = effective_now_epoch.match?(/\A[0-9]+\z/) ? Time.at(effective_now_epoch.to_i) : Time.now
gib = 1024.0**3
deadband_bytes = balance.fetch("deadband_gib").to_f * gib
reserve_bytes = balance.fetch("emergency_reserve_gib").to_f * gib
stale_after_seconds = balance.fetch("quota_stale_after_seconds").to_i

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
    "normal_eligible" => normal_eligible,
    "emergency_eligible" => emergency_eligible,
    "eligibility_reason" => reason,
    "profile_path" => profile_path
  }
end

normal = entries.select { |entry| entry["normal_eligible"] }
emergency = entries.select { |entry| entry["emergency_eligible"] }
current = entries.find { |entry| entry["id"] == current_provider_id }
preferred = nil
decision_reason = nil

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
  most_remaining = normal.max_by { |entry| entry.dig("quota", "remaining_bytes") || -1 }
  if current && current["normal_eligible"]
    gap = most_remaining.dig("quota", "remaining_bytes").to_i - current.dig("quota", "remaining_bytes").to_i
    if gap <= deadband_bytes
      preferred = current
      decision_reason = "current_within_deadband"
    else
      preferred = most_remaining
      decision_reason = "higher_remaining_outside_deadband"
    end
  else
    preferred = most_remaining
    decision_reason = "current_not_normal_eligible"
  end
end

ordered = []
ordered << preferred if preferred
normal.sort_by { |entry| -(entry.dig("quota", "remaining_bytes") || -1) }.each do |entry|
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
   entry.dig("quota", "total_bytes"), entry.dig("quota", "expires_at")]
end

sanitized_entries = entries.map { |entry| entry.reject { |key, _value| key == "profile_path" } }
puts JSON.generate(
  "schema" => "mihomo-wifi-auto-switcher/quota-decision/v1",
  "timestamp" => now.iso8601,
  "metric" => balance.fetch("metric"),
  "deadband_gib" => balance.fetch("deadband_gib").to_f,
  "emergency_reserve_gib" => balance.fetch("emergency_reserve_gib").to_f,
  "quota_stale_after_seconds" => stale_after_seconds,
  "current_provider_id" => current_provider_id.to_s,
  "preferred_provider_id" => preferred && preferred["id"],
  "decision_reason" => decision_reason,
  "provider_order" => ordered.map { |entry| entry["id"] },
  "providers" => sanitized_entries,
  "quota_signature" => Digest::SHA256.hexdigest(JSON.generate(quota_signature_parts)),
  "node_signature" => Digest::SHA256.hexdigest(JSON.generate(node_signature_parts))
)
