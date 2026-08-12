#!/usr/bin/env ruby

require "fileutils"
require "json"
require "optparse"
require "set"
require "yaml"

options = {}
OptionParser.new do |parser|
  parser.banner = "Usage: build-runtime-config.rb --config PATH"
  parser.on("--config PATH", "Path to the local JSON configuration") { |value| options[:config] = value }
end.parse!
abort "error=config_required" unless options[:config]

def load_yaml(path)
  if YAML.respond_to?(:unsafe_load_file)
    YAML.unsafe_load_file(path)
  else
    YAML.load_file(path)
  end
rescue Psych::Exception => error
  abort "error=yaml_parse_failed file=#{File.basename(path)} detail=#{error.message}"
end

def absolute_path(value, fallback)
  candidate = value.nil? || value.to_s.empty? ? fallback : value.to_s
  File.expand_path(candidate)
end

def ensure_descendant!(path, parent)
  expanded_path = File.expand_path(path)
  expanded_parent = File.expand_path(parent)
  return if expanded_path.start_with?(expanded_parent + File::SEPARATOR)

  abort "error=runtime_dir_outside_app_data"
end

def remote_profile!(profiles_config, app_data_dir, name)
  item = Array(profiles_config["items"]).find do |candidate|
    candidate.is_a?(Hash) && candidate["type"] == "remote" && candidate["name"] == name
  end
  abort "error=remote_profile_not_found profile=#{name}" unless item

  path = File.join(app_data_dir, "profiles", item["file"].to_s)
  abort "error=remote_profile_cache_not_found profile=#{name}" unless File.file?(path)

  [item, path, load_yaml(path)]
end

def deep_copy(value)
  Marshal.load(Marshal.dump(value))
end

def compile_pattern(value, label)
  Regexp.new(value.to_s, Regexp::IGNORECASE)
rescue RegexpError => error
  abort "error=invalid_#{label}_pattern detail=#{error.message}"
end

config_path = File.expand_path(options.fetch(:config))
abort "error=config_not_found" unless File.file?(config_path)
config = JSON.parse(File.read(config_path))

home_dir = Dir.home
default_app_data = File.join(home_dir, "Library", "Application Support", "io.github.clash-verge-rev.clash-verge-rev")
app_data_dir = absolute_path(config.dig("runtime", "app_data_dir"), default_app_data)
runtime_dir = absolute_path(config.dig("runtime", "runtime_dir"), File.join(app_data_dir, "mihomo-wifi-auto-switcher"))
ensure_descendant!(runtime_dir, app_data_dir)

profiles_path = File.join(app_data_dir, "profiles.yaml")
original_config_path = File.join(app_data_dir, "clash-verge.yaml")
abort "error=profiles_index_not_found" unless File.file?(profiles_path)
abort "error=original_config_not_found" unless File.file?(original_config_path)
profiles_config = load_yaml(profiles_path)

primary_config = config.dig("profiles", "primary") || abort("error=primary_profile_required")
primary_name = primary_config["name"].to_s
primary_node = primary_config["pinned_node"].to_s
selector_group = primary_config["selector_group"].to_s
abort "error=primary_profile_required" if primary_name.empty?
abort "error=primary_node_required" if primary_node.empty?
abort "error=primary_selector_group_required" if selector_group.empty?

fallback_configs = Array(config.dig("profiles", "fallbacks"))
abort "error=at_least_two_fallback_profiles_required" if fallback_configs.length < 2

fallback_ids = fallback_configs.map { |entry| entry["id"].to_s }
fallback_names = fallback_configs.map { |entry| entry["name"].to_s }
prefixes = fallback_configs.map { |entry| entry["node_prefix"].to_s }
abort "error=fallback_id_required" if fallback_ids.any?(&:empty?)
abort "error=fallback_profile_name_required" if fallback_names.any?(&:empty?)
abort "error=fallback_prefix_required" if prefixes.any?(&:empty?)
abort "error=duplicate_fallback_ids" unless fallback_ids.uniq.length == fallback_ids.length
abort "error=duplicate_fallback_profile_names" unless fallback_names.uniq.length == fallback_names.length
abort "error=duplicate_fallback_prefixes" unless prefixes.uniq.length == prefixes.length
prefixes.combination(2) do |left, right|
  abort "error=overlapping_fallback_prefixes" if left.start_with?(right) || right.start_with?(left)
end

active_group = config.dig("groups", "active").to_s
primary_group = config.dig("groups", "primary").to_s
abort "error=active_group_required" if active_group.empty?
abort "error=primary_group_required" if primary_group.empty?

region_order = Array(config.dig("regions", "order")).map(&:to_s)
abort "error=region_order_required" if region_order.empty?
abort "error=region_order_must_end_with_other" unless region_order.last == "other"
abort "error=duplicate_region_names" unless region_order.uniq.length == region_order.length
patterns = config.dig("regions", "patterns") || {}
region_patterns = region_order.reject { |region| region == "other" }.to_h do |region|
  value = patterns[region].to_s
  abort "error=region_pattern_required region=#{region}" if value.empty?
  [region, compile_pattern(value, region)]
end
excluded_pattern_value = config.dig("regions", "excluded_name_pattern").to_s
non_node_pattern_value = config.dig("regions", "non_node_name_pattern").to_s
abort "error=excluded_name_pattern_required" if excluded_pattern_value.empty?
abort "error=non_node_name_pattern_required" if non_node_pattern_value.empty?
excluded_pattern = compile_pattern(excluded_pattern_value, "excluded_name")
non_node_pattern = compile_pattern(non_node_pattern_value, "non_node_name")

fallback_group_names = fallback_configs.flat_map do |fallback|
  groups = fallback["groups"] || abort("error=fallback_groups_required provider=#{fallback["id"]}")
  region_order.map do |region|
    value = groups[region].to_s
    abort "error=fallback_group_required provider=#{fallback["id"]} region=#{region}" if value.empty?
    value
  end
end
all_wrapper_groups = [active_group, primary_group] + fallback_group_names
abort "error=wrapper_group_names_must_be_unique" unless all_wrapper_groups.uniq.length == all_wrapper_groups.length

primary_item, primary_path, primary_profile = remote_profile!(profiles_config, app_data_dir, primary_name)
base = deep_copy(primary_profile)
base_proxies = Array(base["proxies"])
base_groups = Array(base["proxy-groups"])

if base_proxies.any? { |proxy| proxy.is_a?(Hash) && prefixes.any? { |prefix| proxy["name"].to_s.start_with?(prefix) } }
  abort "error=fallback_prefix_collides_with_primary_profile"
end
if base_groups.any? { |group| group.is_a?(Hash) && all_wrapper_groups.include?(group["name"].to_s) }
  abort "error=wrapper_group_name_collides_with_primary_profile"
end
primary_proxy = base_proxies.find { |proxy| proxy.is_a?(Hash) && proxy["name"] == primary_node }
abort "error=primary_node_not_found_in_profile" unless primary_proxy
selector = base_groups.find { |group| group.is_a?(Hash) && group["name"] == selector_group }
abort "error=primary_selector_group_not_found" unless selector
abort "error=primary_node_not_in_selector_group" unless Array(selector["proxies"]).include?(primary_node)

fallback_sources = fallback_configs.map do |fallback|
  item, path, profile = remote_profile!(profiles_config, app_data_dir, fallback.fetch("name"))
  [fallback, item, path, profile]
end

fallback_proxies = []
region_groups = []
provider_manifest = []

fallback_sources.each do |fallback, item, _path, profile|
  prefix = fallback.fetch("node_prefix")
  provider_id = fallback.fetch("id")
  groups = fallback.fetch("groups")
  selected = region_order.to_h { |region| [region, []] }
  selected_original_names = Set.new
  excluded_count = 0
  non_node_count = 0

  Array(profile["proxies"]).each do |proxy|
    next unless proxy.is_a?(Hash)
    original_name = proxy["name"].to_s
    next if original_name.empty?
    if original_name.match?(non_node_pattern)
      non_node_count += 1
      next
    end
    if original_name.match?(excluded_pattern)
      excluded_count += 1
      next
    end

    region = region_patterns.find { |_label, pattern| original_name.match?(pattern) }&.first || "other"
    copy = deep_copy(proxy)
    copy["name"] = "#{prefix}#{original_name}"
    selected.fetch(region) << copy
    selected_original_names.add(original_name)
  end
  abort "error=no_eligible_fallback_nodes provider=#{provider_id}" if selected.values.all?(&:empty?)

  selected.values.flatten.each do |proxy|
    dialer_proxy = proxy["dialer-proxy"].to_s
    next if dialer_proxy.empty?
    abort "error=fallback_dialer_proxy_not_selected provider=#{provider_id}" unless selected_original_names.include?(dialer_proxy)
    proxy["dialer-proxy"] = "#{prefix}#{dialer_proxy}"
  end

  selected.each do |region, proxies|
    next if proxies.empty?
    fallback_proxies.concat(proxies)
    region_groups << {
      "name" => groups.fetch(region),
      "type" => "select",
      "proxies" => proxies.map { |proxy| proxy.fetch("name") }
    }
  end

  provider_manifest << {
    "id" => provider_id,
    "name" => fallback.fetch("name"),
    "uid" => item["uid"],
    "node_prefix" => prefix,
    "included_node_count" => selected.values.sum(&:length),
    "regions" => selected.transform_values(&:length),
    "excluded_node_count" => excluded_count,
    "non_node_record_count" => non_node_count,
    "groups" => groups
  }
end

all_proxy_names = (base_proxies + fallback_proxies).map { |proxy| proxy["name"] if proxy.is_a?(Hash) }.compact
abort "error=duplicate_proxy_names_after_prefixing" unless all_proxy_names.uniq.length == all_proxy_names.length

proxy_names = Set.new(base_proxies.map { |proxy| proxy["name"] if proxy.is_a?(Hash) }.compact)
group_map = base_groups.each_with_object({}) do |group, index|
  index[group["name"]] = group if group.is_a?(Hash) && group["name"]
end
primitive_policies = Set.new(%w[DIRECT REJECT REJECT-DROP PASS COMPATIBLE])
can_reach_proxy = lambda do |policy_name, visiting|
  return true if proxy_names.include?(policy_name)
  return false if primitive_policies.include?(policy_name)
  return false if visiting.include?(policy_name)
  group = group_map[policy_name]
  return false unless group
  return true unless Array(group["use"]).empty?
  next_visiting = visiting.dup.add(policy_name)
  Array(group["proxies"]).any? { |member| can_reach_proxy.call(member, next_visiting) }
end

rewritten_rules = 0
base["rules"] = Array(base["rules"]).map do |rule|
  next rule unless rule.is_a?(String)
  fields = rule.split(",")
  next rule if fields.length < 2
  policy_index = fields.last == "no-resolve" ? fields.length - 2 : fields.length - 1
  policy_name = fields[policy_index]
  next rule unless can_reach_proxy.call(policy_name, Set.new)
  fields[policy_index] = active_group
  rewritten_rules += 1
  fields.join(",")
end

base["proxies"] = base_proxies + fallback_proxies
base["proxy-groups"] = base_groups + [
  {"name" => primary_group, "type" => "select", "proxies" => [primary_node]},
  *region_groups,
  {"name" => active_group, "type" => "select", "proxies" => [primary_group] + region_groups.map { |group| group["name"] }}
]

FileUtils.mkdir_p(runtime_dir, mode: 0o700)
File.chmod(0o700, runtime_dir)
output_path = File.join(runtime_dir, "runtime-config.yaml")
manifest_path = File.join(runtime_dir, "runtime-manifest.json")
temporary_path = "#{output_path}.tmp.#{$$}"
File.open(temporary_path, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |file| file.write(YAML.dump(base)) }
File.rename(temporary_path, output_path)
File.chmod(0o600, output_path)

source_paths = [config_path, profiles_path, primary_path] + fallback_sources.map { |_fallback, _item, path, _profile| path }
source_files = source_paths.uniq.map do |path|
  {"path" => path, "mtime_epoch" => File.mtime(path).to_i}
end
manifest = {
  "schema" => "mihomo-wifi-auto-switcher/runtime-manifest/v2",
  "generated_at" => Time.now.strftime("%Y-%m-%dT%H:%M:%S%z"),
  "generated_at_epoch" => Time.now.to_i,
  "runtime_config" => output_path,
  "original_config" => original_config_path,
  "source_files" => source_files,
  "primary_profile" => {"uid" => primary_item["uid"], "name" => primary_name, "pinned_node" => primary_node},
  "fallback_profiles" => provider_manifest,
  "groups" => {
    "active" => active_group,
    "primary" => primary_group,
    "fallbacks" => provider_manifest.to_h { |entry| [entry["id"], entry["groups"]] }
  },
  "region_order" => region_order,
  "excluded_regions_enforced" => true,
  "rewritten_proxy_rules" => rewritten_rules,
  "mixed_port" => base["mixed-port"],
  "tun_enabled" => base.dig("tun", "enable") == true
}
manifest_tmp = "#{manifest_path}.tmp.#{$$}"
File.open(manifest_tmp, File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |file|
  file.write(JSON.pretty_generate(manifest) + "\n")
end
File.rename(manifest_tmp, manifest_path)
File.chmod(0o600, manifest_path)

puts JSON.generate(
  "status" => "prepared",
  "runtime_config" => output_path,
  "manifest" => manifest_path,
  "fallback_provider_count" => provider_manifest.length,
  "fallback_candidate_count" => provider_manifest.sum { |entry| entry["included_node_count"] },
  "rewritten_proxy_rules" => rewritten_rules
)
