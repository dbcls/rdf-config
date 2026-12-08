# frozen_string_literal: true

require_relative 'splitter'

class RDFConfig
  class ModelGenerator
    class Void
      module Endpoint
        SD_ENDPOINT      = VoidSplitter::SD + 'endpoint'
        VOID_ENDPOINT    = VoidSplitter::VOID + 'sparqlEndpoint'
        SD_DEFAULT_DS    = VoidSplitter::SD + 'defaultDataset'
        SD_NAMED_GRAPH   = VoidSplitter::SD + 'namedGraph'

        module_function

        def generate_yaml_file(path, output)
          rows = []
          extract(path).each do |ep, g|
            rows << [ep, g]
          end

          rows = rows.uniq.sort
          pairs = rows.map { |r| r.last(2) }.uniq
          yaml = to_yaml(pairs)
          File.write(output, yaml, encoding: 'UTF-8')
        rescue VoidSplitter::ParseError => e
          abort "Turtle syntax error (#{path}): #{e.message}"
        rescue SystemCallError => e
          abort "Error: #{e.message}"
        end

        def extract(path)
          parser = VoidSplitter::TurtleParser.new(File.read(path, encoding: 'UTF-8')).parse
          index = Hash.new { |h, k| h[k] = [] }
          parser.triples.each { |s, p, o| index[s] << [p, o] }

          values = ->(subj, pred) { index[subj].filter_map { |p, o| o if p.value == pred } }

          service_ep = Hash.new { |h, k| h[k] = [] }
          index.each_key do |svc|
            next unless values.(svc, VoidSplitter::RDF_TYPE).any? { |o| o.value == VoidSplitter::SD_SERVICE }

            eps = values.(svc, SD_ENDPOINT)
            values.(svc, SD_DEFAULT_DS).each do |ds|
              values.(ds, SD_NAMED_GRAPH).each { |g| service_ep[g].concat(eps) }
            end
          end

          pairs = []
          index.each_key do |node|
            names = values.(node, VoidSplitter::SD_NAME).select(&:iri?)
            next if names.empty?

            eps = values.(node, SD_ENDPOINT) + values.(node, VOID_ENDPOINT)
            eps = service_ep[node] if eps.empty?
            if eps.empty?
              names.each { |n| warn "[WARN] #{File.basename(path)}: Unknown endpoint: #{n.value}" }
              next
            end

            eps.map(&:value).uniq.product(names.map(&:value)).each { |pair| pairs << pair }
          end
          pairs.uniq
        end

        def to_yaml(pairs)
          by_ep = Hash.new { |h, k| h[k] = [] }
          pairs.each { |ep, g| by_ep[ep] << g }
          ranked = by_ep.transform_values { |gs| gs.uniq.sort }
                        .sort_by { |ep, gs| [-gs.size, ep] }

          blocks = ranked.each_with_index.map do |(ep, graphs), i|
            key, comment =
              case i
              when 0 then ['endpoint', 'Primay SPARQL endpoint']
              when 1 then ['another_endpoint', 'Another SPARQL endpoint']
              else        ["another_endpoint_#{i}", 'Another SPARQL endpoint']
              end
            # lines = ["#{key}:", "  - #{yaml_scalar(ep)}  # #{comment}", '  - graph:']
            lines = ["#{key}:", "  - #{yaml_scalar(ep)}", '  - graph:']
            lines.concat(graphs.map { |g| "    - #{yaml_scalar(g)}" })
            lines.join("\n")
          end
          blocks.empty? ? "{}\n" : blocks.join("\n\n") + "\n"
        end

        def yaml_scalar(str)
          plain = str.match?(/\A[^\s\-?:,\[\]{}#&*!|>'"%@`]/) &&
                  !str.match?(/: |\s#|[\x00-\x1f]|\s\z/)
          plain ? str : str.dump
        end
      end
    end
  end
end
