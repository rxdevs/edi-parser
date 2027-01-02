# frozen_string_literal: true

module EdiScanner
  module Base
    # Puts an application's field rules in place of a type's defaults.
    # A rule that can't work raises at once, so a typo is not mistaken for a missing value.
    module Overrides
      # What a type is. Everything else in DEFAULTS is a section of fields that an application can override.
      SETTINGS = %i[document_type first_segment item_segment summary_segments codes_start lists levels].freeze
      OPTIONS = %i[segment index after_qualifier qualifier type transform required].freeze
      OUTSIDE = %w[SE GE IEA].freeze # the end of a document, a group and a file

      module_function

      # @return [Hash] a new hash; the defaults are never changed
      # @raise [ConfigurationError]
      def apply(defaults, overrides)
        overrides.each_with_object(defaults.dup) do |(section, rules), result|
          fields = defaults.except(*SETTINGS)[section]
          raise ConfigurationError, "Unknown section #{section.inspect}" unless fields
          raise ConfigurationError, "#{section} needs a hash of fields" unless rules.is_a?(Hash)

          rules.each { |name, rule| check(section, name, rule, defaults) }
          result[section] = fields.merge(rules) { |_, default, rule| { **rule, type: type_for(rule, default) }.compact }
          check_one_segment(section, result)
        end
      end

      # A proc gets the text from the file and makes the value itself. A name is still cleaned first.
      def type_for(rule, default)
        default[:type] unless rule.key?(:transform) && default[:type] != :text
      end

      def check(section, name, rule, defaults)
        default = defaults[section][name]
        problem = default ? problem_with(rule, default[:type]) : 'is not a field of this type'
        problem ||= place_problem(section, rule, defaults) || transform_problem(rule) || required_problem(section, rule)
        raise ConfigurationError, "#{section} #{name.inspect} #{problem}" if problem
      end

      # Says what is wrong with a rule, or returns nil.
      def problem_with(rule, type)
        return 'needs a hash' unless rule.is_a?(Hash)

        unknown = rule.keys - OPTIONS
        return "has an unknown option: #{unknown.map(&:inspect).join(', ')}" if unknown.any?
        return "can't change its type" if rule.key?(:type) && rule[:type] != type
        return 'needs a segment in the document, such as REF' unless segment?(rule[:segment])
        return 'needs index or after_qualifier, not both' unless rule.key?(:index) ^ rule.key?(:after_qualifier)
        return 'needs an index from 1' if rule.key?(:index) && !position?(rule[:index])
        return 'has a blank after_qualifier' if rule.key?(:after_qualifier) && !text?(rule[:after_qualifier])

        'needs an index and a value in each qualifier' if rule.key?(:qualifier) && !conditions?(rule[:qualifier])
      end

      def segment?(id)
        id.is_a?(String) && id.match?(Envelope::SEGMENT_ID) && !OUTSIDE.include?(id)
      end

      def position?(index)
        index.is_a?(Integer) && index.positive?
      end

      # One text or a list of them.
      def text?(value)
        texts = [value].flatten
        texts.any? && texts.all? { |text| text.is_a?(String) && !text.empty? }
      end

      def conditions?(qualifier)
        conditions = [qualifier].flatten
        conditions.any? && conditions.all? do |condition|
          condition.is_a?(Hash) && condition.size == 2 && position?(condition[:index]) && text?(condition[:value])
        end
      end

      # Some segments are read in one part of the document only, so elsewhere a value would be nil in every file.
      def place_problem(section, rule, defaults)
        part = part_of(rule[:segment], defaults)
        return if [nil, section].include?(part)
        return if part != :header && defaults[:lists].fetch(part, {}).value?(section)

        "can't be in #{rule[:segment]}, only #{part == :item ? 'an item' : "a #{part}"} field can"
      end

      def part_of(segment, defaults)
        return :header if Envelope::LEVELS.include?(segment)
        return :item if segment == defaults[:item_segment]

        :summary if defaults[:summary_segments].include?(segment)
      end

      def transform_problem(rule)
        return unless rule.key?(:transform)
        return 'needs a proc as its transform' unless rule[:transform].respond_to?(:call)

        'needs a transform that takes one value' unless takes_one_value?(rule[:transform])
      end

      # Only a lambda and a method refuse a wrong number of values. That would look like a problem in the file.
      def takes_one_value?(transform)
        return true if !transform.respond_to?(:arity) || (transform.is_a?(Proc) && !transform.lambda?)

        [1, -1, -2].include?(transform.arity) # -1 and -2 also take more, or none
      end

      def required_problem(section, rule)
        return unless rule.key?(:required)
        return 'needs true or false as required' unless [true, false].include?(rule[:required])

        "can't be required, only an item field can" unless section == :item
      end

      # Each SAC is one charge, so a charge read from two segments would become two charges,
      # unless a level says that the second one belongs to the first.
      def check_one_segment(section, defaults)
        return unless defaults[:lists].each_value.any? { |lists| lists.value?(section) }

        segments = defaults[section].values.map { |rule| rule[:segment] }.uniq
        level = defaults.dig(:levels, section)
        return if level ? (segments - [level[:starts], *level[:holds]]).empty? : segments.one?

        place = level ? [level[:starts], *level[:holds]].join(', ') : 'one segment'
        raise ConfigurationError, "All #{section} fields must come from #{place}, not #{segments.join(' and ')}"
      end
    end
  end
end
