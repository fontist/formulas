#!/usr/bin/env ruby
# frozen_string_literal: true

# Applies/verifies `weight:` declarations in Formulas/**.yml from the archive
# weights dataset (fontist/fontist-archive-private `bin/build --weights-only`,
# keyed by each style's post_script_name).
#
# Decision rules mirror the merged manual pass (fontist/formulas#302), which
# operationalizes fontist/fontist#575's two-layer design:
#
#   * canonical-named style whose OS/2 disagrees with the canonical CSS number:
#     Bold-class (>= 700) → declare the canonical number (legacy files whose
#     OS/2 lies are pinned at the name's true weight); lighter classes →
#     report only (a Regular-less family's normal-face ambiguity needs human
#     judgment, and fontist's Layer 1 lets the file value stand meanwhile)
#   * canonical-named style whose OS/2 agrees → no declaration (self-resolves
#     at lookup)
#   * folded named-instance style (family_name "Nacelle SemiBold",
#     preferred_family_name "Nacelle", preferred_type "SemiBold") → declare
#     the weight its preferred_type names, although it self-resolves at
#     lookup: the declaration is what selects the family for a weights
#     request, and without it only the base family's Regular and Italic
#     install (fontist/formulas#327). A cut that also differs in width or
#     optical size ("Condensed Bold", "08 Regular") names no weight and
#     falls through to the rules above
#   * style names with no weight token at all (bare Italic/Oblique) → no
#     declaration (self-resolvers)
#   * nonstandard vendor style names (Book, Plain, Demi, Chancery, …) →
#     declare the face's own OS/2 value, recorded permanently
#   * Regular-less families (no style resolves to 400) → report only
#
# Idempotent: existing `weight:` declarations are kept and verified — a
# declaration that disagrees with the computed decision is reported, never
# rewritten.
#
# Usage:
#   ruby .github/scripts/sync_weights.rb --weights-dir weights --formulas-dir Formulas [--dry-run]

require "yaml"
require "date"
require "json"
require "optparse"

CANONICAL = {
  "thin" => 100, "hairline" => 100,
  "extralight" => 200, "ultralight" => 200,
  "light" => 300,
  "regular" => 400, "normal" => 400,
  "medium" => 500,
  "semibold" => 600, "demibold" => 600,
  "bold" => 700,
  "extrabold" => 800, "ultrabold" => 800,
  "black" => 900, "heavy" => 900,
}.freeze

options = { dry_run: false }
OptionParser.new do |opts|
  opts.banner = "Usage: ruby sync_weights.rb [options]"
  opts.on("--weights-dir DIR") { |d| options[:weights_dir] = d }
  opts.on("--formulas-dir DIR") { |d| options[:formulas_dir] = d }
  opts.on("--dry-run") { options[:dry_run] = true }
end.parse!

%i[weights_dir formulas_dir].each do |k|
  raise OptionParser::MissingArgument, k unless options[k]
end

stats = Hash.new(0)
reports = Hash.new { |h, k| h[k] = [] }
changed_files = []

# "Bold Italic" → "Bold"; "SemiBold" → "SemiBold"; "Italic" → nil.
def weight_token(type)
  tokens = type.to_s.scan(/[A-Z][a-z]*|[a-z]+|[A-Z]+(?![a-z])/).map(&:downcase)
  tokens.find { |t| CANONICAL.key?(t) }
end

def italic_only?(type)
  %w[Italic Oblique].any? { |w| type.to_s.include?(w) } && weight_token(type).nil?
end

# The RIBBI scheme folds a weight it cannot name as a subfamily into the
# family name, so the style's own type reads "Regular" and its true weight
# survives only in the typographic pair (fontist/formulas#327).
def folded_named_instance?(style)
  preferred = style["preferred_family_name"]
  !preferred.nil? && !preferred.casecmp?(style["family_name"].to_s)
end

# The weight a folded style's preferred_type names, when it names a weight
# and nothing else ("SemiBold", "Black Italic" → 600, 900); nil for a cut
# that also differs in width or optical size ("Condensed Bold", "08 Regular").
def preferred_weight(style)
  words = style["preferred_type"].to_s.downcase.split
  words.reject! { |w| %w[italic oblique].include?(w) }
  CANONICAL[words.join]
end

def effective_weight(style, os2)
  declared = style["weight"]
  return declared.to_i unless declared.nil?

  token = weight_token(style["type"])
  canonical = token && CANONICAL[token]
  return canonical if canonical && os2 == canonical

  os2
end

# Anchors the insertion on the style's own block: its font line when the
# style declares one — PostScript names repeat across a variable file and
# its static instance and across per-format entries, so a PostScript-name
# anchor would answer for the wrong occurrence — else its post_script_name
# line. The weight goes under the block's type line, however far the
# block's description pushes the anchor away.
def insert_weight(path, style, value, comment, stats)
  lines = File.readlines(path, chomp: true)
  if style["font"]
    anchor_re = /^\s*font:\s*#{Regexp.escape(style["font"])}\s*$/
  elsif style["post_script_name"]
    anchor_re = /^\s*post_script_name:\s*#{Regexp.escape(style["post_script_name"])}\s*$/
  else
    return false
  end

  anchor_idx = lines.index { |l| l =~ anchor_re }
  return false unless anchor_idx

  block_start = anchor_idx.downto(0).find { |i| lines[i] =~ /^\s*-\s/ }
  return false unless block_start

  type_idx = (block_start..anchor_idx).find { |i| lines[i] =~ /^\s*-?\s*type:/ }
  return false unless type_idx

  indent = lines[anchor_idx][/^\s*/]
  lines.insert(type_idx + 1, "#{indent}weight: #{value}    # fontist/fontist#575: #{comment}")
  File.write(path, lines.join("\n") + "\n")
  stats[:declared] += 1
  true
end

# A style is identified by its PostScript name and its font filename:
# importer output can carry several styles under one PostScript name (the
# variable file and its static instance, or one entry per format), and a
# PostScript-name join alone would answer for the wrong occurrence.
def load_style_registry(yaml)
  by_key = {}
  by_font = {}
  by_ps = Hash.new { |h, k| h[k] = [] }
  (yaml["fonts"] || []).each do |family|
    (family["styles"] || []).each do |style|
      ps = style["post_script_name"]
      if ps
        by_key[[ps, style["font"]]] = style
        by_ps[ps] << style
      elsif style["font"]
        # Legacy top-level formulas (adobe_reader_*.yml etc.) declare only
        # font: filenames — reachable through the dataset font_file fallback.
        by_font[style["font"]] = style
      end
    end
  end
  { by_key: by_key, by_font: by_font, by_ps: by_ps,
    all: by_key.values + by_font.values }
end

def style_for_face(face, registry)
  ps = face["ps_name"]
  font = face["font_file"]
  return registry[:by_key][[ps, font]] if font && registry[:by_key].key?([ps, font])

  return registry[:by_font][font] if font && registry[:by_font].key?(font)

  registry[:by_ps][ps].first
end

def style_identity(style)
  style["post_script_name"] ? [style["post_script_name"], style["font"]] : style["font"]
end

def os2_for_style(style, os2_by_key)
  ps = style["post_script_name"]
  font = style["font"]
  return os2_by_key[[ps, font]] if ps && font && os2_by_key.key?([ps, font])

  return os2_by_key[font] if font && os2_by_key.key?(font)

  os2_by_key[ps] if ps
end

weights_files = Dir.glob(File.join(options[:weights_dir], "**", "*.json")).sort
raise "no weights dataset under #{options[:weights_dir]}" if weights_files.empty?

weights_files.each do |wf|
  data = JSON.parse(File.read(wf))
  formula_path = File.join(options[:formulas_dir], data["formula_path"])
  unless File.exist?(formula_path)
    stats[:missing_formula] += 1
    next
  end

  yaml = YAML.safe_load_file(formula_path, permitted_classes: [Date])
  registry = load_style_registry(yaml)

  # OS/2 weight per style, reached by the same identity the face join uses:
  # [post_script_name, font filename], the font filename, then the name.
  os2_by_key = {}
  data["faces"].each do |face|
    os2_by_key[[face["ps_name"], face["font_file"]]] = face["weight_class"] if face["font_file"]
    os2_by_key[face["font_file"]] = face["weight_class"] if face["font_file"]
    os2_by_key[face["ps_name"]] = face["weight_class"]
  end
  effective = {}
  registry[:all].each do |style|
    effective[style_identity(style)] = effective_weight(style, os2_for_style(style, os2_by_key))
  end

  if registry[:all].any? && registry[:all].all? { |s| effective[style_identity(s)] != 400 }
    rel = data["formula_path"]
    family = (yaml["fonts"] || []).map { |f| f["name"] }.join(", ")
    reports[:"Regular-less family (needs per-family judgment)"] << "#{rel} — #{family}"
    stats[:regular_less_families] += 1
  end

  edits = []
  data["faces"].each do |face|
    style = style_for_face(face, registry)
    unless style
      stats[:unmatched_ps] += 1
      reports["face without matching formula style"] << "#{data['formula_path']} — #{face['ps_name']}"
      next
    end

    os2 = face["weight_class"]
    if style["weight"]
      declared = style["weight"].to_i
      expected = effective_weight(style, os2)
      if declared != expected
        reports["existing weight disagrees with computed decision"] <<
          "#{data['formula_path']} — #{face['ps_name']}: declared #{declared}, computed #{expected}"
      end
      stats[:kept] += 1
      next
    end

    if os2.nil?
      stats[:no_os2] += 1
      reports["no OS/2 weight readable"] << "#{data['formula_path']} — #{face['ps_name']}"
      next
    end

    folded_weight = folded_named_instance?(style) ? preferred_weight(style) : nil
    if folded_weight
      if os2 == folded_weight || folded_weight >= 700
        edits << [style, folded_weight,
                  "named-instance family carries its preferred_type weight (fontist/formulas#327)"]
      else
        stats[:lighter_mismatch_reported] += 1
        reports["folded named-instance style ships OS/2 #{os2} for preferred_type #{folded_weight} (left to Tier 1)"] <<
          "#{data['formula_path']} — #{face['ps_name']} (#{style['preferred_type']})"
      end
      next
    end

    type = style["type"]
    if italic_only?(type)
      stats[:self_resolving] += 1
      next
    end

    token = weight_token(type)
    if token
      canonical = CANONICAL[token]
      if os2 == canonical
        stats[:self_resolving] += 1
      elsif canonical >= 700
        edits << [style, canonical, "legacy file ships usWeightClass=#{os2}"]
      else
        stats[:lighter_mismatch_reported] += 1
        reports["canonical #{canonical}-class style ships OS/2 #{os2} (left to Tier 1)"] <<
          "#{data['formula_path']} — #{face['ps_name']} (#{type})"
      end
    else
      edits << [style, os2, "vendor style name, OS/2 value recorded"]
    end
  end

  next if edits.empty?

  unless options[:dry_run]
    edits.each do |style, value, comment|
      # Several faces of one archive share a post_script_name and resolve to
      # the same style; once one face has written the declaration the style
      # must read as declared, or every following face stacks another
      # identical `weight:` line onto the block (the stacked Lato lines).
      next if style["weight"]

      next unless insert_weight(formula_path, style, value, comment, stats)

      style["weight"] = value
    end
  else
    stats[:declared] += edits.size
  end
  changed_files << data["formula_path"]
end

puts "weights files: #{weights_files.size}"
puts stats.map { |k, v| "#{k}: #{v}" }.join("\n") unless stats.empty?
unless reports.empty?
  puts "\n--- reports ---"
  reports.each do |kind, items|
    puts "#{kind}: #{items.size}"
    items.sort.each { |i| puts "  #{i}" }
  end
end
puts "\nchanged files: #{changed_files.size}"
puts changed_files.sort
exit 0
