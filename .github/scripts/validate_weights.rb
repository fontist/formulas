#!/usr/bin/env ruby
# frozen_string_literal: true

# Declared-weight validation for fontist formulas (v5 schema).
#
# Fontist resolves a cut's declaration by [family_name, type]
# (fontist/fontist#603): two styles of one formula that share the key would
# let whichever comes last answer for both, silently, so the same family and
# type may not declare two weights within one formula. The same family and
# type may not declare different weights in two different formulas either:
# a weights request reads the declarations of the formula at the family's
# key while the located cuts come from every formula that ships the family,
# so a stale or mis-synced sibling (the legacy Lato formula declaring its
# Regular 100, the Hairline file's value) overrides the real one. A
# single-weight vendor family or a folded named-instance family states its
# own weight per style and is checked by the same rules; a base family's
# Regular stating its file's true OS/2 value is honest data and is not
# policed here.
#
# Usage: ruby .github/scripts/validate_weights.rb [--directory Formulas] [--only PATHS] [--json-output FILE]

require "yaml"
require "optparse"
require "date"
require "json"
require "time"

class ValidateWeights
  def initialize(args)
    OptionParser.new do |opts|
      opts.banner = "Usage: ruby validate_weights.rb [options]"

      opts.on("--directory DIR", "Directory to scan for formulas") do |dir|
        @directory = dir
      end

      opts.on("--only PATHS", "Comma-separated list of formula paths (skip glob)") do |paths|
        @only = paths.split(",").map(&:strip).reject(&:empty?)
      end

      opts.on("--json-output FILE", "Write structured results as JSON") do |file|
        @json_output = file
      end
    end.parse!

    @directory ||= "Formulas"
    @errors = []
    @warnings = []
    @total = 0
    @corpus = Hash.new { |h, k| h[k] = {} }
    @started_at = Time.now.utc
  end

  def call
    paths = @only || Dir.glob(File.join(@directory, "**", "*.yml")).sort
    paths.each { |path| validate(path) }
    load_corpus if @only
    check_corpus(only: @only)

    report
    write_json_results if @json_output
    exit(@errors.empty? ? 0 : 1)
  end

  private

  # With --only only the changed formulas are validated, but a cross-formula
  # disagreement involves a sibling the change did not touch. Load every
  # formula's declarations into the corpus so check_corpus can see them.
  def load_corpus
    Dir.glob(File.join(@directory, "**", "*.yml")).sort.each do |path|
      yaml = YAML.safe_load_file(path, permitted_classes: [Date])
      next unless yaml.is_a?(Hash)

      (yaml["fonts"] || []).each do |family|
        (family["styles"] || []).each do |style|
          next if style["weight"].nil?

          key = [style["family_name"].to_s.downcase, style["type"].to_s.downcase]
          @corpus[key][path] = style["weight"].to_i
        end
      end
    rescue Psych::Exception
      next
    end
  end

  def validate(path)
    yaml = YAML.safe_load_file(path, permitted_classes: [Date])
    return unless yaml.is_a?(Hash)

    @total += 1
    declarations = Hash.new { |h, k| h[k] = [] }
    (yaml["fonts"] || []).each do |family|
      (family["styles"] || []).each do |style|
        next if style["weight"].nil?

        key = [style["family_name"].to_s.downcase, style["type"].to_s.downcase]
        label = style["post_script_name"] || style["font"] || family["name"]
        declarations[key] << [label, style["weight"].to_i]
        @corpus[key][path] = style["weight"].to_i
      end
    end

    declarations.each do |(family_name, type), entries|
      next if entries.map(&:last).uniq.size == 1

      listed = entries.map { |name, weight| "#{name}=#{weight}" }.join(", ")
      @errors << { file: path, message:
        "[#{family_name}, #{type}] declares more than one weight (#{listed}); " \
        "fontist resolves one declaration per family and type, so the winner " \
        "would be arbitrary" }
    end
  rescue Psych::Exception => e
    @errors << { file: path, message: "unreadable YAML (#{e.message})" }
  end

  def check_corpus(only: nil)
    @corpus.each do |(family_name, type), by_formula|
      next if by_formula.values.uniq.size == 1
      next if only && (by_formula.keys & only).empty?

      listed = by_formula.sort.map { |path, weight| "#{path}=#{weight}" }.join(", ")
      # fontist/formulas#347 aligned the corpus (the Google 250s were the
      # served files' OS/2, recorded under the canonical named-instance
      # weights); a disagreement is now a failure, not a warning.
      @errors << { file: by_formula.keys.sort.first, message:
        "[#{family_name}, #{type}] declares different weights in different " \
        "formulas (#{listed}); a weights request reads the declarations of " \
        "the formula at the family's key while the located cuts come from " \
        "every formula that ships the family, so the siblings cannot agree " \
        "to disagree" }
    end
  end

  def report
    puts "Formulas with weights checked: #{@total}"
    if @errors.empty?
      puts "No weight declaration problems found"
    else
      puts "\n#{@errors.size} weight declaration problem(s):"
      @errors.sort_by { |e| e[:file].to_s }.each { |e| puts "  #{e[:file]}: #{e[:message]}" }
    end
    unless @warnings.empty?
      puts "\n#{@warnings.size} cross-formula weight disagreement(s) (reported, not failing):"
      @warnings.sort_by { |w| [w[:file].to_s, w[:message]] }.each { |w| puts "  #{w[:file]}: #{w[:message]}" }
    end
  end

  def write_json_results
    failures = @errors.map do |e|
      {
        "formula" => File.basename(e[:file], ".yml"),
        "formula_path" => e[:file],
        "message" => e[:message],
        "severity" => "error",
      }
    end
    File.write(@json_output, JSON.pretty_generate(
      "check" => "weights",
      "platform" => "all",
      "scope" => @only ? "changed" : "full",
      "started_at" => @started_at.iso8601,
      "completed_at" => Time.now.utc.iso8601,
      "summary" => {
        "total" => @total,
        "passed" => @total - @errors.size,
        "failed" => @errors.size,
        "warnings" => @warnings.size,
        "skipped" => 0,
      },
      "failures" => failures,
      "warnings" => @warnings.map do |w|
        {
          "formula" => File.basename(w[:file], ".yml"),
          "formula_path" => w[:file],
          "message" => w[:message],
          "severity" => "warning",
        }
      end,
    ))
  end
end

ValidateWeights.new(ARGV).call
