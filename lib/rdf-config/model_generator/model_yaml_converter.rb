# frozen_string_literal: true

require 'rdf-config/config'
require 'rdf-config/model'

class RDFConfig
  class ModelGenerator
    class ModelYamlConverter
      VAR_LINE = /\A(?<indent>\s*-\s+)(?<var>[a-z0-9_]+):\s+(?<value>\S+)(?<comment>\s*#.*)?\z/
      VAR_PARENT_LINE = /\A(?<indent>\s*-\s+)(?<var>[a-z0-9_]+):\s*\z/
      SUBJECT_LINE = /\A-\s+(?<subject>\w+):\s*\z/            # "- RefExSample:"
      PREDICATE_LINE = /\A\s{2}-\s+(?<predicate>[\w:]+):\s*\z/ # "  - dcterms:identifier:"

      def initialize(config_dir, subject_names)
        @config_dir = config_dir
        @subject_names = subject_names

        @model = Model.new(Config.new(@config_dir))
        @example_value = {}
      end

      def convert
        lines = File.read(File.join(@config_dir, 'model.yaml')).lines.map(&:chomp)
        out = []
        subject = nil
        predicate = nil
        i = 0

        while i < lines.size
          line = lines[i]

          if (m = line.match(SUBJECT_LINE))
            subject = m[:subject]
            predicate = nil
            new_value = transform(subject: subject, predicate: nil, var: nil, value: nil, children: nil, xsd_type: nil)
            new_value = "<#{new_value}>" if new_value.to_s.start_with?('http')
            line = "- #{subject} #{new_value}:"
          elsif (m = line.match(PREDICATE_LINE))
            predicate = m[:predicate]
          elsif predicate && (m = line.match(VAR_PARENT_LINE))
            base = indent_width(line)
            j = i + 1
            j += 1 while j < lines.size && !lines[j].strip.empty? && indent_width(lines[j]) > base
            child_lines = lines[(i + 1)...j]
            children = child_lines.map { |l| l.strip.sub(/\A-\s+/, '').sub(/\s*#.*\z/, '') }

            new_value = transform(subject: subject, predicate: predicate, var: m[:var],
                                  value: nil, children: children, xsd_type: nil)
            if new_value.nil?
              out << line
              out.concat(child_lines)
            else
              out << "#{m[:indent]}#{m[:var]}: #{yaml_scalar(new_value)}"
            end
            i = j
            next
          elsif predicate && (m = line.match(VAR_LINE))
            xsd_type = m[:comment]&.sub(/\A\s*#\s*/, '')&.strip
            new_value = transform(subject: subject, predicate: predicate, var: m[:var],
                                  value: m[:value], children: [], xsd_type: xsd_type)
            line = "#{m[:indent]}#{m[:var]}: #{yaml_scalar(new_value, xsd_type: xsd_type)}#{m[:comment]}" unless new_value.nil?
          end

          out << line
          i += 1
        end

        out
      end

      private

      def transform(subject:, predicate:, var:, value:, children:, xsd_type:)
        if value.nil? && children.is_a?(Array) && !(children & @subject_names).empty? ||
           @subject_names.include?(value)
          return nil
        end

        if var.nil?
          key = subject.to_sym
          triples = @model.triples_by_subject_name(subject)
          var = triples.select do |triple|
            !triple.predicates.last.rdf_type? &&
              !triple.object.name.to_s.empty? &&
              !@subject_names.include?(triple.object.name)
          end.first.object.name
        else
          key = var.to_sym
        end
        example_values = ExampleValue.get(@config_dir, var, subject_name: subject)
        example_values.first[key]
      end

      def yaml_scalar(value, xsd_type: nil)
        if xsd_type == 'xsd:string'
          s = value.to_s
          s.match?(/\A[A-Za-z_][\w.\-]*\z/) ? s : %("#{s.gsub('\\', '\\\\\\').gsub('"', '\"')}")
        else
          value.to_s
        end
      end

      def indent_width(line)
        line[/\A\s*/].size
      end
    end
  end
end
