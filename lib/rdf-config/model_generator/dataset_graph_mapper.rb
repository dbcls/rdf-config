# frozen_string_literal: true

require 'json'

class RDFConfig
  class ModelGenerator
    class DatasetGraphMapper
      class GraphFileNotFound < StandardError; end

      GRAPH_FILE = 'graph.tsv'
      IRI_PATTERN = %r{\A(?:https?|urn|ftp|file):\S+\z}i
      DEFAULT_OPTIONS = { label: 'graph', format: 'tsv', output: nil, header: true }

      attr_reader :graph_dataset_rows

      def initialize(graph_tsv_dir, **opts)
        @graph_tsv_dir = graph_tsv_dir
        @options = DEFAULT_OPTIONS.merge(opts)

        @graph_dataset_rows = [] # [graph, dataset]
        @empty_graph_datasets = []
      end

      def output_mapping
        read_graph_tsv_files

        out =
          case @options[:format]
          when 'json'
            map = @graph_dataset_rows.group_by(&:first).transform_values { |v| v.map(&:last) }
            JSON.pretty_generate(map) + "\n"
          when 'csv'
            CSV.generate do |csv|
              csv << %w[graph dataset] if @options[:header]
              @graph_dataset_rows.each { |r| csv << r }
            end
          else
            lines = @graph_dataset_rows.map { |r| r.join("\t") }
            lines.unshift("graph\tdataset") if @options[:header]
            lines.join("\n") + "\n"
          end

        if @options[:output]
          File.write(@options[:output], out)
          warn "Exported #{@graph_dataset_rows.size} records (#{files.size} datasets) to #{@options[:output]}."
        else
          $stdout.write(out)
        end
      end

      def read_graph_tsv_files
        files = Dir.glob(File.join(@graph_tsv_dir, '*', GRAPH_FILE)).sort
        raise GraphFileNotFound, "#{@graph_tsv_dir}/*/#{GRAPH_FILE} not found" if files.empty?

        files.each do |path|
          dataset = File.basename(File.dirname(path))
          graphs = read_graphs(path, @options[:label], dataset)
          next if graphs.nil?

          @empty_graph_datasets << dataset if graphs.empty?
          graphs.each { |g| @graph_dataset_rows << [g, dataset] }
        end
        @graph_dataset_rows.sort!

        @graph_dataset_rows.group_by(&:first).each do |graph, v|
          next if v.size <= 1

          warn "[warn] The same graph exists in multiple datasets: #{graph} (#{v.map(&:last).join(', ')})"
        end
        warn "[warn] Datasets without the graph: #{@empty_graph_datasets.join(', ')}" unless @empty_graph_datasets.empty?
      end

      private

      def read_graphs(graph_file_path, label, dataset)
        target = normalize_label(label)
        graph_idx = nil
        graphs = []

        File.foreach(graph_file_path, chomp: true, encoding: 'UTF-8') do |line|
          line = line.delete_suffix("\r")
          next if line.strip.empty?

          cells = line.split("\t", -1)

          if graph_idx.nil?
            graph_idx = cells.index { |c| normalize_label(c) == target }
            unless graph_idx
              warn "[warn] #{dataset}: Column \"#{label}\" not found in the header (header: #{cells.join(', ')})"
              return nil
            end
            next
          end

          next if line.lstrip.start_with?('#')

          value = cells[graph_idx].to_s.strip
          value = value[1..-2] if value.start_with?('<') && value.end_with?('>')
          next if value.empty?

          warn "[warn] #{dataset}: Some values are not IRIs: #{value}" unless value.match?(IRI_PATTERN)
          graphs << value
        end

        warn "[warn] #{dataset}: #{GRAPH_FILE} is empty" if graph_idx.nil?
        graphs.uniq
      end

      def normalize_label(label)
        label.to_s.delete_prefix("﻿").strip.delete_prefix('#').strip.delete_prefix('"').delete_suffix('"').downcase
      end

      def iri?(value)
        value.match?(IRI_PATTERN)
      end
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  graph_tsv_dir = File.join('..', '..', '..', 'work/dataset_graph_mapping')
  graph_tsv_dir = File.absolute_path(graph_tsv_dir, __dir__)
  puts "graph.tsv directory: #{graph_tsv_dir}"

  mapper = RDFConfig::ModelGenerator::DatasetGraphMapper.new(
    graph_tsv_dir, format: 'tsv'
  )
  mapper.output_mapping
end
