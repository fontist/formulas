#!/usr/bin/env ruby
# frozen_string_literal: true

# Declared-weight validation for fontist formulas (v5 schema).
#
# Fontist resolves a cut's declaration by [family_name, type]
# (fontist/fontist#603): two styles of one formula that share the key would
# let whichever comes last answer for both, silently, so the same family and
# type may not declare two weights. Single-weight vendor families and folded
# named-instance families state their own weight per style and are checked by
# the same rule; a base family's Regular stating its file's true OS/2 value
# is honest data and is not policed here.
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
    @total = 0
    @started_at = Time.now.utc
  end

  def call
    paths = @only || Dir.glob(File.join(@directory, "**", "*.yml")).sort
    paths.each { |path| validate(path) }

    report
    write_json_results if @json_output
    exit(@errors.empty? ? 0 : 1)
  end

  private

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

  def report
    puts "Formulas with weights checked: #{@total}"
    if @errors.empty?
      puts "No weight declaration problems found"
    else
      puts "\n#{@errors.size} weight declaration problem(s):"
      @errors.sort_by { |e| e[:file].to_s }.each { |e| puts "  #{e[:file]}: #{e[:message]}" }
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
        "warnings" => 0,
        "skipped" => 0,
      },
      "failures" => failures,
      "warnings" => [],
    ))
  end
end

ValidateWeights.new(ARGV).call
