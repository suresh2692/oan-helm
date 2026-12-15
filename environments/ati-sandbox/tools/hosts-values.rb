# Writes values/hosts/<release>.yaml: the chart values that give every web address of a release its ATI name,
# <name><hostSuffix>.<baseDomain> (values/domain.yaml), where the chart writes <name>.<baseDomain>.
#
#   ruby tools/hosts-values.rb <chart archive or directory> <release> <namespace> <values file> > values/hosts/<file>
#
# Run from environments/ati, with helm on PATH (local `helm template` only; no cluster). Re-run it after changing the
# chart version (the pin files) or hostSuffix/baseDomain; the install scripts refuse a render that still has a
# <name>.<baseDomain> host. The chart archives: commons-base from OpenG2P's repository (install/commons.sh base
# downloads it; URL and sha256 in commons-base.chart), commons-services from ../../repository/, farmer from oan-helm's
# staging channel (install/farmer.sh). Example:
#   ruby tools/hosts-values.rb ../../repository/openg2p-commons-services-1.0.0-dev.58.tgz commons-services commons \
#     values/commons-services.yaml > values/hosts/commons-services.yaml
#
# How: every value (chart defaults, enabled or not, subcharts by alias, then the values file) whose text holds
# '<name>.{{ ...global.baseDomain... }}' gets '<name><hostSuffix>.' instead (a list is replaced whole). Values the
# values file sets itself are left to it (listed on stderr: write the ATI name there). Then each override is dropped
# again if the release renders the same without it, so the file holds only what changes the release. Last, the render
# is checked: hosts under baseDomain that still lack the suffix are listed on stderr.
require 'yaml'
require 'tmpdir'
require 'open3'

chart, release, namespace, values_file = ARGV
abort 'usage: ruby tools/hosts-values.rb <chart> <release> <namespace> <values file>' unless values_file
domain_file = 'values/domain.yaml'
g = (YAML.safe_load(File.read(domain_file)) || {})['global'] || {}
base = g['baseDomain'] or abort "global.baseDomain not set in #{domain_file}"
suffix = g['hostSuffix'] or abort "global.hostSuffix not set in #{domain_file}"
PREFIX = (g['hostPrefix'] || '').to_s   # SANDBOX: "sandbox-" (sandbox-<name>-oan); empty on prod
RE = /([a-z0-9-]+)\.(\{\{-?\s*(?:tpl\s+)?\.Values\.global\.baseDomain(?:\s+\$)?\s*-?\}\})/

def deep_merge(a, b)
  return b unless a.is_a?(Hash) && b.is_a?(Hash)
  a.merge(b) { |_, x, y| deep_merge(x, y) }
end

def dig_path(h, path)
  path.reduce(h) { |n, k| n.is_a?(Hash) ? n[k] : nil }
end

def set_path(h, path, v)
  *head, last = path
  head.reduce(h) { |n, k| n[k] ||= {} }[last] = v
end

def subst(node, suffix)
  case node
  when String then node.gsub(RE) { "#{PREFIX}#{$1}#{suffix}.#{$2}" }
  when Array then node.map { |x| subst(x, suffix) }
  when Hash then node.each_with_object({}) { |(k, v), o| o[k] = subst(v, suffix) }
  else node
  end
end

def hit?(node)
  case node
  when String then RE.match?(node)
  when Array then node.any? { |x| hit?(x) }
  when Hash then node.values.any? { |x| hit?(x) }
  else false
  end
end

def to_values_yaml(h)
  h.empty? ? "{}\n" : h.to_yaml(line_width: -1).sub(/\A---\n/, "")
end

def leaves(h, path = [], acc = [])
  h.each { |k, v| v.is_a?(Hash) ? leaves(v, path + [k], acc) : acc << (path + [k]) }
  acc
end

def without(h, path)
  copy = Marshal.load(Marshal.dump(h))
  nodes = [copy]
  path[0..-2].each { |k| nodes << nodes.last[k] }
  nodes.last.delete(path.last)
  (path.length - 1).downto(1) { |i| nodes[i - 1].delete(path[i - 1]) if nodes[i].empty? }
  copy
end

# Chart values with its subcharts' defaults under their alias; subchart globals merged into the top-level global.
def chart_values(dir)
  values = YAML.safe_load(File.read(File.join(dir, 'values.yaml')), aliases: true) || {}
  meta = YAML.safe_load(File.read(File.join(dir, 'Chart.yaml'))) || {}
  (meta['dependencies'] || []).each do |dep|
    sub = File.join(dir, 'charts', dep['name'])
    unless File.directory?(sub)
      tgz = Dir[File.join(dir, 'charts', "#{dep['name']}-*.tgz")].first or next
      out = Dir.mktmpdir
      system('tar', '-xzf', tgz, '-C', out) or abort "cannot unpack #{tgz}"
      sub = File.join(out, dep['name'])
    end
    sv = chart_values(sub)
    values['global'] = deep_merge(sv.delete('global') || {}, values['global'] || {})
    key = dep['alias'] || dep['name']
    values[key] = deep_merge(sv, values[key] || {})
  end
  values
end

dir = chart
unless File.directory?(chart)
  dir = Dir.mktmpdir
  system('tar', '-xzf', chart, '-C', dir) or abort "cannot unpack #{chart}"
  dir = Dir[File.join(dir, '*', 'Chart.yaml')].first.then { |f| File.dirname(f) }
end
meta = YAML.safe_load(File.read(File.join(dir, 'Chart.yaml')))
mine = YAML.safe_load(File.read(values_file), aliases: true) || {}
eff = deep_merge(chart_values(dir), mine)

overrides = {}
left_to_values_file = []
walk = lambda do |node, path|
  if node.is_a?(Hash)
    node.each { |k, v| walk.call(v, path + [k]) }
  elsif hit?(node)
    if (1..path.length).any? { |i| !dig_path(mine, path[0, i]).nil? && !dig_path(mine, path[0, i]).is_a?(Hash) }
      # The values file's own value: only reported, and only while it still has a <name>.<baseDomain> host.
      left_to_values_file << path.join('.') if node.to_s.scan(RE).any? { |n, _| !(n.end_with?(suffix) && n.start_with?(PREFIX)) }
    else
      set_path(overrides, path, subst(node, suffix))
    end
  end
end
walk.call(eff, [])

tmp = Dir.mktmpdir
render = lambda do |ov|
  File.write(File.join(tmp, 'hosts.yaml'), to_values_yaml(ov))
  out, err, st = Open3.capture3('helm', 'template', release, dir, '-n', namespace, '-f', domain_file,
                                '-f', File.join(tmp, 'hosts.yaml'), '-f', values_file)
  abort "helm template failed: #{err}" unless st.success?
  # Comparable form: generated passwords (Secret data) and checksum annotations differ between two runs, so a Secret
  # value is reduced to the host names in it.
  docs = []
  YAML.load_stream(out) do |d|
    next unless d.is_a?(Hash)
    %w[data stringData].each do |k|
      next unless d['kind'] == 'Secret' && d[k].is_a?(Hash)
      d[k] = d[k].map do |n, v|
        text = k == 'data' ? v.to_s.unpack1('m') : v.to_s
        [n, text.scan(/[a-z0-9-]+\.#{Regexp.escape(base)}/).uniq.sort]
      end.sort
    end
    out_s = d.to_yaml.lines.reject { |l| l =~ /checksum\/|values-checksum|hook-stamps/ }.join
    docs << out_s
  end
  [docs.sort.join, out]
end

reference, = render.call(overrides)
leaves(overrides).each do |p|
  trial = without(overrides, p)
  overrides = trial if render.call(trial).first == reference
end

_, final = render.call(overrides)
esc = Regexp.escape(base)
lacking = final.scan(/(?<![a-z0-9.-])([a-z0-9][a-z0-9-]*)\.#{esc}\b/).flatten.uniq.reject { |n| n.end_with?(suffix) && n.start_with?(PREFIX) }
warn "#{values_file} sets these itself (give them the #{suffix} name there): #{left_to_values_file.join(', ')}" unless left_to_values_file.empty?
warn "still without #{suffix} in the render (fixed in the chart's templates, not values): #{lacking.map { |n| "#{n}.#{base}" }.join(', ')}" unless lacking.empty?

puts <<~HEAD
  # Web addresses of release `#{release}` (#{meta['name']} #{meta['version']}): the chart writes <name>.<baseDomain>,
  # ATI's names are <name>#{suffix}.<baseDomain> (values/domain.yaml). Written by tools/hosts-values.rb from the chart's
  # own defaults; re-run it after a chart version or hostSuffix change, do not edit by hand. Only values that change
  # what the chart renders. The install script passes this file after values/domain.yaml, before #{values_file}.
HEAD
puts to_values_yaml(overrides)
