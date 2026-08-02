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

  profile_path = File.join(app_data_dir, "profiles", item["file"].to_s)
  abort "error=remote_profile_cache_not_found profile=#{name}" unless File.file?(profile_path)

  [item, profile_path, load_yaml(profile_path)]
end

def deep_copy(value)
  Marshal.load(Marshal.dump(value))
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
primary_name = config.dig("profiles", "primary", "name") or abort "error=primary_profile_required"
fallback_name = config.dig("profiles", "fallback", "name") or abort "error=fallback_profile_required"
primary_node = config.dig("profiles", "primary", "pinned_node") or abort "error=primary_node_required"
selector_group = config.dig("profiles", "primary", "selector_group") or abort "error=primary_selector_group_required"
candidate_pattern = config.dig("profiles", "fallback", "candidate_name_pattern") or abort "error=fallback_candidate_pattern_required"

active_group = config.dig("groups", "active") or abort "error=active_group_required"
primary_group = config.dig("groups", "primary") or abort "error=primary_group_required"
fallback_group = config.dig("groups", "fallback") or abort "error=fallback_group_required"
fallback_prefix = config.dig("groups", "fallback_node_prefix") or abort "error=fallback_prefix_required"
abort "error=fallback_prefix_required" if fallback_prefix.empty?
abort "error=wrapper_group_names_must_be_unique" unless [active_group, primary_group, fallback_group].uniq.length == 3

begin
  fallback_pattern = Regexp.new(candidate_pattern, Regexp::IGNORECASE)
rescue RegexpError => error
  abort "error=invalid_candidate_pattern detail=#{error.message}"
end

primary_item, primary_path, primary_profile = remote_profile!(profiles_config, app_data_dir, primary_name)
fallback_item, fallback_path, fallback_profile = remote_profile!(profiles_config, app_data_dir, fallback_name)
base = deep_copy(primary_profile)

base_proxies = Array(base["proxies"])
wrapper_groups = Set.new([active_group, primary_group, fallback_group])
base_groups = Array(base["proxy-groups"])
if base_proxies.any? { |proxy| proxy.is_a?(Hash) && proxy["name"].to_s.start_with?(fallback_prefix) }
  abort "error=fallback_prefix_collides_with_primary_profile"
end
if base_groups.any? { |group| group.is_a?(Hash) && wrapper_groups.include?(group["name"]) }
  abort "error=wrapper_group_name_collides_with_primary_profile"
end

primary_proxy = base_proxies.find { |proxy| proxy.is_a?(Hash) && proxy["name"] == primary_node }
abort "error=primary_node_not_found_in_profile" unless primary_proxy

selector = base_groups.find { |group| group.is_a?(Hash) && group["name"] == selector_group }
abort "error=primary_selector_group_not_found" unless selector
unless Array(selector["proxies"]).include?(primary_node)
  abort "error=primary_node_not_in_selector_group"
end

fallback_proxies = Array(fallback_profile["proxies"]).each_with_object([]) do |proxy, selected|
  next unless proxy.is_a?(Hash)

  original_name = proxy["name"].to_s
  next unless original_name.match?(fallback_pattern)

  copy = deep_copy(proxy)
  copy["name"] = "#{fallback_prefix}#{original_name}"
  selected << copy
end
abort "error=no_fallback_candidates" if fallback_proxies.empty?

selected_original_names = fallback_proxies.map { |proxy| proxy["name"].delete_prefix(fallback_prefix) }.to_set
fallback_proxies.each do |proxy|
  dialer_proxy = proxy["dialer-proxy"]
  next if dialer_proxy.nil? || dialer_proxy.to_s.empty?

  unless selected_original_names.include?(dialer_proxy)
    abort "error=fallback_dialer_proxy_not_selected"
  end
  proxy["dialer-proxy"] = "#{fallback_prefix}#{dialer_proxy}"
end

duplicate_names = fallback_proxies.group_by { |proxy| proxy["name"] }.select { |_name, values| values.length > 1 }.keys
abort "error=duplicate_fallback_candidate_names" unless duplicate_names.empty?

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
  {
    "name" => primary_group,
    "type" => "select",
    "proxies" => [primary_node]
  },
  {
    "name" => fallback_group,
    "type" => "select",
    "proxies" => fallback_proxies.map { |proxy| proxy["name"] }
  },
  {
    "name" => active_group,
    "type" => "select",
    "proxies" => [primary_group, fallback_group]
  }
]

FileUtils.mkdir_p(runtime_dir, mode: 0o700)
File.chmod(0o700, runtime_dir)
output_path = File.join(runtime_dir, "runtime-config.yaml")
manifest_path = File.join(runtime_dir, "runtime-manifest.json")

temporary_path = "#{output_path}.tmp.#{$$}"
File.open(temporary_path, File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |file|
  file.write(YAML.dump(base))
end
File.rename(temporary_path, output_path)
File.chmod(0o600, output_path)

source_files = [profiles_path, primary_path, fallback_path].map do |path|
  { "path" => path, "mtime_epoch" => File.mtime(path).to_i }
end
manifest = {
  "schema" => "mihomo-wifi-auto-switcher/runtime-manifest/v1",
  "generated_at" => Time.now.strftime("%Y-%m-%dT%H:%M:%S%z"),
  "generated_at_epoch" => Time.now.to_i,
  "runtime_config" => output_path,
  "original_config" => original_config_path,
  "source_files" => source_files,
  "primary_profile" => {
    "uid" => primary_item["uid"],
    "name" => primary_name,
    "pinned_node" => primary_node
  },
  "fallback_profile" => {
    "uid" => fallback_item["uid"],
    "name" => fallback_name,
    "candidate_count" => fallback_proxies.length
  },
  "groups" => {
    "active" => active_group,
    "primary" => primary_group,
    "fallback" => fallback_group
  },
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
  "fallback_candidate_count" => fallback_proxies.length,
  "rewritten_proxy_rules" => rewritten_rules
)
