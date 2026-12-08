# frozen_string_literal: true

class RDFConfig
  class ModelGenerator
    class UnsupportedFormat < StandardError; end

    DEFAULT_INPUT_FORMAT = 'void'
    DEFAULT_PARSER_TYPE = 'turtle'

    def initialize(**opts)
      @opts = opts

      @parser_type = @opts[:parser_type] || DEFAULT_PARSER_TYPE

      @input_format = @opts[:input] || DEFAULT_INPUT_FORMAT
      @input_format = @input_format[1..-1] if @input_format.start_with?(':')

      @output_dir = @opts[:output].first
      @input_file = @opts[:output].last

      @opts.merge!(senbero: true)
    end

    def generate
      generator.generate
    end

    def generator
      case @input_format
      when 'void'
        case @parser_type
        when 'turtle'
          require_relative 'model_generator/void/turtle_parser'
          Void::TurtleParser.new(@input_file, @output_dir, **@opts)
        when 'lines'
          require_relative 'model_generator/void/ntriples_lines_parser'
          Void::NTriplesLinesParser.new(@input_file, @output_dir, **@opts)
        when 'query'
          require_relative 'model_generator/void/query_parser'
          Void::QueryParser.new(@input_file, @output_dir, **@opts)
        end
      else
        raise UnsupportedFormat, %(Format "#{@input_format}" is not supported.)
      end
    end
  end
end
