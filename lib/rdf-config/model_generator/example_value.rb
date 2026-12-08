# frozen_string_literal: true

require 'sparql/client'
require 'rdf-config/config'
require 'rdf-config/sparql'

class RDFConfig
  class ModelGenerator
    module ExampleValue
      module_function

      def get(config_dir, variable_name, subject_name: nil)
        config = Config.new(config_dir)
        endpoint = config.endpoint['endpoint'].first

        opts = if subject_name.nil?
                 { query: variable_name }
               else
                 { query: [subject_name, variable_name] }
               end
        sparql_generator = SPARQL.new(config, opts)
        query = sparql_generator.generate

        sparql_search(endpoint, query)
      end

      def sparql_search(endpoint, query)
        sleep 1
        client = ::SPARQL::Client.new(endpoint)
        results = client.query(query)

        results.map do |solution|
          solution.to_h.transform_values(&:to_s)
        end
      end
    end
  end
end
