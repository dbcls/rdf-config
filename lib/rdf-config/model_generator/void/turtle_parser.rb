# frozen_string_literal: true

require "strscan"
require "json"
require "optparse"
require "set"
require "uri"

require_relative 'ntriples_lines_parser'
require_relative 'splitter'
require_relative 'endpoint'
require_relative '../dataset_graph_mapper'
require_relative '../mix_in/ntriples'
require_relative '../model_yaml_converter'

class RDFConfig
  class ModelGenerator
    RDF_NS  = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    XSD_NS  = "http://www.w3.org/2001/XMLSchema#"
    VOID_NS = "http://rdfs.org/ns/void#"
    SBM_NS  = "http://sparqlbuilder.org/2015/09/rdf-metadata-schema#"
    SD_NS   = "http://www.w3.org/ns/sparql-service-description#"

    SD_NAME = "#{SD_NS}name"

    # Predicates to extract (output follows this order)
    TARGET_PREDICATES = {
      "void:class"             => "#{VOID_NS}class",
      "void:classPartition"    => "#{VOID_NS}classPartition",
      "void:propertyPartition" => "#{VOID_NS}propertyPartition",
      "void:property"          => "#{VOID_NS}property",
      "sbm:classRelation"      => "#{SBM_NS}classRelation",
      "sbm:subjectClass"       => "#{SBM_NS}subjectClass",
      "sbm:objectClass"        => "#{SBM_NS}objectClass",
      "sbm:objectDatatype"     => "#{SBM_NS}objectDatatype",
      "sd:endpoint"            => "#{SD_NS}endpoint",
      "sd:graph"               => "#{SD_NS}graph"
    }.freeze

    # ---------------------------------------------------------------------------
    # RDF term (IRI / blank node / literal)
    # ---------------------------------------------------------------------------
    Term = Struct.new(:type, :value, :lang, :datatype) do
      def iri?     = type == :iri
      def bnode?   = type == :bnode
      def literal? = type == :literal
      def node?    = iri? || bnode?

      # N-Triples-like notation (shortened to prefixed names when -c is given)
      def to_display(compactor = nil)
        case type
        when :iri   then compactor ? compactor.call(value) : value
        when :bnode then "_:#{value}"
        else
          s = %("#{value.gsub(/["\\\n\r\t]/, '"' => '\\"', '\\' => '\\\\', "\n" => '\\n', "\r" => '\\r', "\t" => '\\t')}")
          if lang
            "#{s}@#{lang}"
          elsif datatype && datatype != "#{XSD_NS}string"
            "#{s}^^#{compactor ? compactor.call(datatype) : "<#{datatype}>"}"
          else
            s
          end
        end
      end
    end

    class Void
      class TurtleParser < NTriplesLinesParser
        def initialize(input_file, output_dir, **opts)
          super

          @output_base_dir = @output_dir
        end

        def generate
          @void_file = @input_file
          process_void_file(@void_file)
        end

        def generate_all
          void_file_dir = File.absolute_path(
            File.join('..', '..', '..', '..', 'work/model_generator/input/per_dataset'),
            __dir__
          )
          Dir.glob(File.join(void_file_dir, '*.ttl')).each do |void_file|
            # next unless File.basename(void_file, '.ttl') == 'refex'
            warn "Processing: #{void_file}"
            @void_file = void_file
            process_void_file(void_file)
          end
        end

        def process_void_file(void_file)
          clear

          dataset_name = File.basename(void_file, '.ttl')
          # @output_dir = File.join(@output_base_dir, dataset_name)
          read_user_defined_prefix

          extractor = Extractor.new(void_file)
          result = extractor.extract
          warn "Warning: no matching sd:name found" if result.empty?
          compactor = nil
          void_data = Writer.hash(result, compactor)

          process_dataset(dataset_name, void_data)
        end

        def process_dataset(dataset_name, void_data)
          # @output_dir = File.join(@output_base_dir, dataset_name)
          FileUtils.mkdir_p(@output_dir) unless File.exist?(@output_dir)

          void_data.each_value do |void_datum|
            parse_for(void_datum)
          end

          # warn "Generating model.yaml and prefix.yaml in the #{@output_dir}"
          output_model
          output_prefix
          output_endpoint(@void_file)

          converter = ModelYamlConverter.new(@output_dir, @subject_names)
          converted_yaml = converter.convert
          File.open(model_yaml_file, 'w') do |f|
            f.puts converted_yaml
          end

          # run_senbero if @opts[:senbero]
          YAML.safe_load_file("#{@output_dir}/model.yaml", permitted_classes: [Date, Time])
          # warn "model.yaml and prefix.yaml have been successfully generated in the #{@output_dir}"
        rescue StandardError => e
          # puts "===== #{dataset_name} ====="
          puts "#{e.class}: #{e.message}"
        end

        def output_endpoint(void_file)
          Endpoint.generate_yaml_file(void_file, endpoint_yaml_file)
        end

        def generate_old
          graph_tsv_dir = File.join('..', '..', '..', '..', 'work/model_generator/dataset_graph_mapping')
          graph_tsv_dir = File.absolute_path(graph_tsv_dir, __dir__)
          dataset_graph_mapper = DatasetGraphMapper.new(graph_tsv_dir)
          dataset_graph_mapper.read_graph_tsv_files
          @graph_dataset_rows = dataset_graph_mapper.graph_dataset_rows

          void = graph_data
          dataset = graphs_by_dataset(void.keys)
          dataset.each do |dataset_name, graph_uris|
            process_dataset(dataset_name, graph_uris, void)
            clear
          end
        end

        def process_dataset_old(dataset_name, graph_uris, void_data)
          @output_dir = File.join(@output_base_dir, dataset_name)
          FileUtils.mkdir_p(@output_dir) unless File.exist?(@output_dir)

          graph_uris.each do |graph_uri|
            data = void_data[graph_uri]
            parse_for(data)
          end

          # warn "Generating model.yaml and prefix.yaml in the #{@output_dir}"
          output_model
          output_prefix
          begin
            # run_senbero if @opts[:senbero]
            YAML.safe_load_file("#{@output_dir}/model.yaml", permitted_classes: [Date, Time])
            # warn "model.yaml and prefix.yaml have been successfully generated in the #{@output_dir}"
          rescue StandardError => e
            puts "===== #{dataset_name} ====="
            puts "#{e.class}: #{e.message}"
          end
        end

        def graphs_by_dataset(graph_uris)
          targets = graph_uris.map { |g| g.to_s.strip.delete_prefix('<').delete_suffix('>') }.to_set

          @graph_dataset_rows.each_with_object(Hash.new { |h, k| h[k] = [] }) do |(graph, dataset), result|
            result[dataset] << graph if targets.include?(graph) && !result[dataset].include?(graph)
          end.to_h
        end

        def graph_data
          extractor = Extractor.new(@input_file)
          result = extractor.extract
          warn "Warning: no matching sd:name found" if result.empty?
          # compactor = extractor.compactor
          compactor = nil
          Writer.hash(result, compactor)
        end

        def parse_for(void_data)
          void_data.each do |predicate_uri, subject_object_pairs|
            subject_object_pairs.each do |so|
              subject = so['subject']
              object = so['object']
              case predicate_uri
              when TARGET_PREDICATES['void:class']
                # object is resource class URI
                add_subject_class_uri(object)
              when TARGET_PREDICATES['void:propertyPartition']
                # object is subject URI or blank node which contains
                # void:property, sbm:classRelation
                # add_sd_graph(subject)
                # @sd_graph[subject][:property_partitions] << object
                add_property_partition(object)
              when TARGET_PREDICATES['void:property']
                # object is property URI
                add_property(subject, object)
                add_triple_by_property_partition_object(subject)
              when TARGET_PREDICATES['sbm:classRelation']
                # object is subject URI or blank node which contains
                # sbm:subjectClass, sbm:objectClass or sbm:objectDatatype
                add_class_relation(object, property_partition_object: subject)
                add_triple_by_class_relation_subject(object)
              when TARGET_PREDICATES['sbm:subjectClass']
                # The class of the subject resource in an RDF triple
                add_class_relation_subject_uri(subject, object)
                add_triple_by_class_relation_subject(subject)
              when TARGET_PREDICATES['sbm:objectDatatype']
                # The datatype of the object literal in an RDF triple
                add_class_relation_object_datatype(subject, object)
                add_triple_by_class_relation_subject(subject)
              when TARGET_PREDICATES['sbm:objectClass']
                # The class of the object resource in an RDF triple
                add_class_relation_object_class(subject, object)
                add_triple_by_class_relation_subject(subject)
              end
            end
          end
        end
      end

      # ---------------------------------------------------------------------------
      # Lightweight Turtle parser (covers the main W3C Turtle syntax)
      #   @prefix / @base / PREFIX / BASE, IRIs, prefixed names, 'a',
      #   blank nodes (_:x, [ ... ]), collections ( ... ),
      #   string literals (short/long, language tags, datatypes), numbers,
      #   booleans, ';' ',' '.'
      # ---------------------------------------------------------------------------
      class Reader
        class ParseError < StandardError; end

        PN_CHARS_BASE = '\p{L}'
        PN_CHARS_U    = "#{PN_CHARS_BASE}_"
        PN_CHARS      = "#{PN_CHARS_U}\\-\\p{N}·̀-ͯ‿-⁀"
        PLX           = %q{%\h\h|\\\\[_~.\-!$&'()*+,;=/?#@%]}

        WS_OR_COMMENT = /(?:\s|#[^\n]*)+/
        IRIREF        = /<((?:[^<>"{}|^`\\\x00-\x20]|\\u\h{4}|\\U\h{8})*)>/
        PNAME_NS      = /([#{PN_CHARS_BASE}](?:[#{PN_CHARS}.]*[#{PN_CHARS}])?)?:/
        PN_LOCAL      = /(?:[#{PN_CHARS_U}:0-9]|#{PLX})(?:[#{PN_CHARS}.:]|#{PLX})*/
        BNODE_LABEL   = /_:([#{PN_CHARS_U}0-9](?:[#{PN_CHARS}.]*[#{PN_CHARS}])?)/
        LANGTAG       = /@([a-zA-Z]+(?:-[a-zA-Z0-9]+)*)/
        STRING_LONG_D = /"""((?:[^"\\]|\\.|"(?!""))*)"""/m
        STRING_LONG_S = /'''((?:[^'\\]|\\.|'(?!''))*)'''/m
        STRING_D      = /"((?:[^"\\\n\r]|\\.)*)"/
        STRING_S      = /'((?:[^'\\\n\r]|\\.)*)'/
        DOUBLE        = /[+-]?(?:\d+\.\d*[eE][+-]?\d+|\.\d+[eE][+-]?\d+|\d+[eE][+-]?\d+)/
        DECIMAL       = /[+-]?\d*\.\d+/
        INTEGER       = /[+-]?\d+/

        ECHAR = { "t" => "\t", "b" => "\b", "n" => "\n", "r" => "\r", "f" => "\f",
                  '"' => '"', "'" => "'", "\\" => "\\" }.freeze

        attr_reader :prefixes

        def initialize(text)
          @ss = StringScanner.new(text)
          @prefixes = {}
          @base = nil
          @bnode_seq = 0
        end

        # Yields each triple as [subject, predicate, object] (all Terms)
        def each_triple(&block)
          @emit = block
          loop do
            skip_ws
            break if @ss.eos?

            statement
          end
        end

        private

        def statement
          if @ss.scan(/@prefix\b/)
            prefix_decl
            expect(".")
          elsif @ss.scan(/@base\b/)
            base_decl
            expect(".")
          elsif @ss.scan(/PREFIX\b/i)
            prefix_decl
          elsif @ss.scan(/BASE\b/i)
            base_decl
          else
            triples
            expect(".")
          end
        end

        def prefix_decl
          skip_ws
          @ss.scan(PNAME_NS) or error("A prefix name is required")
          name = @ss[1].to_s
          skip_ws
          @prefixes[name] = read_iriref.value
        end

        def base_decl
          skip_ws
          @base = read_iriref.value
        end

        def triples
          skip_ws
          if peek?("[")
            subj = blank_node_property_list
            skip_ws
            predicate_object_list(subj) unless peek?(".")
          else
            subj = subject
            predicate_object_list(subj)
          end
        end

        def subject
          skip_ws
          if peek?("(")
            collection
          else
            read_iri_or_bnode or error('subject expected')
          end
        end

        def predicate_object_list(subj)
          loop do
            skip_ws
            pred = verb
            object_list(subj, pred)
            skip_ws
            break unless @ss.scan(/;/)

            # Allow repeated ';' and a trailing ';'
            loop do
              skip_ws
              break unless @ss.scan(/;/)
            end
            skip_ws
            break if peek?(".") || peek?("]") || @ss.eos?
          end
        end

        def verb
          return Term.new(:iri, "#{RDF_NS}type") if @ss.scan(/a(?=[\s<\[("'_:]|$)/)

          read_iri or error("Predicate reqired")
        end

        def object_list(subj, pred)
          loop do
            skip_ws
            @emit.call(subj, pred, object)
            skip_ws
            break unless @ss.scan(/,/)
          end
        end

        def object
          skip_ws
          if peek?("[")
            blank_node_property_list
          elsif peek?("(")
            collection
          else
            read_literal || read_iri_or_bnode || error('object expected')
          end
        end

        def blank_node_property_list
          expect("[")
          node = new_bnode
          skip_ws
          predicate_object_list(node) unless peek?("]")
          expect("]")
          node
        end

        def collection
          expect("(")
          items = []
          loop do
            skip_ws
            break if @ss.scan(/\)/)
            error("')' is required") if @ss.eos?

            items << object
          end
          nil_term = Term.new(:iri, "#{RDF_NS}nil")
          return nil_term if items.empty?

          first = Term.new(:iri, "#{RDF_NS}first")
          rest  = Term.new(:iri, "#{RDF_NS}rest")
          head = node = new_bnode
          items.each_with_index do |item, i|
            @emit.call(node, first, item)
            nxt = i == items.size - 1 ? nil_term : new_bnode
            @emit.call(node, rest, nxt)
            node = nxt
          end
          head
        end

        # --- Lexical ------------------------------------------------------------

        def read_iri_or_bnode
          read_iri || read_bnode
        end

        def read_iri
          if peek?("<")
            read_iriref
          elsif @ss.check(PNAME_NS)
            start = @ss.pos
            @ss.scan(PNAME_NS)
            prefix = @ss[1].to_s
            local = @ss.scan(PN_LOCAL).to_s
            # A trailing '.' terminates the statement, so give it back
            while local.end_with?(".") && !local.end_with?("\\.")
              local = local[0..-2]
              @ss.pos -= 1
            end
            ns = @prefixes.fetch(prefix) do
              @ss.pos = start
              error("undefined prefix: #{prefix}:")
            end
            Term.new(:iri, ns + local.gsub(/\\(.)/, '\1'))
          end
        end

        def read_iriref
          @ss.scan(IRIREF) or error('IRI expected')
          iri = unescape_unicode(@ss[1])
          iri = resolve(iri) if @base && iri !~ /\A[a-zA-Z][a-zA-Z0-9+.\-]*:/
          Term.new(:iri, iri)
        end

        def read_bnode
          if @ss.scan(BNODE_LABEL)
            Term.new(:bnode, "b_#{@ss[1]}")
          elsif @ss.scan(/\[#{WS_OR_COMMENT}?\]/o)
            new_bnode
          end
        end

        def read_literal
          if (str = read_string)
            if @ss.scan(LANGTAG)
              Term.new(:literal, str, @ss[1].downcase, "#{RDF_NS}langString")
            elsif @ss.scan(/\^\^/)
              dt = read_iri or error('datatype IRI expected')
              Term.new(:literal, str, nil, dt.value)
            else
              Term.new(:literal, str, nil, "#{XSD_NS}string")
            end
          elsif @ss.scan(DOUBLE)  then Term.new(:literal, @ss.matched, nil, "#{XSD_NS}double")
          elsif @ss.scan(DECIMAL) then Term.new(:literal, @ss.matched, nil, "#{XSD_NS}decimal")
          elsif @ss.scan(INTEGER) then Term.new(:literal, @ss.matched, nil, "#{XSD_NS}integer")
          elsif @ss.scan(/(true|false)(?![#{PN_CHARS}:])/o)
            Term.new(:literal, @ss[1], nil, "#{XSD_NS}boolean")
          end
        end

        def read_string
          [STRING_LONG_D, STRING_LONG_S, STRING_D, STRING_S].each do |re|
            return unescape_string(@ss[1]) if @ss.scan(re)
          end
          nil
        end

        def unescape_string(s)
          s.gsub(/\\(?:u(\h{4})|U(\h{8})|(.))/m) do
            if $1 || $2 then [($1 || $2).hex].pack("U")
            else ECHAR.fetch($3) { error("invalid escape: \\#{$3}") }
            end
          end
        end

        def unescape_unicode(s)
          s.gsub(/\\u(\h{4})|\\U(\h{8})/) { [($1 || $2).hex].pack("U") }
        end

        def resolve(iri)
          URI.join(@base, iri).to_s
        rescue URI::Error
          @base + iri
        end

        def new_bnode
          @bnode_seq += 1
          Term.new(:bnode, "g#{@bnode_seq}")
        end

        def skip_ws
          @ss.skip(WS_OR_COMMENT)
        end

        def peek?(str)
          @ss.peek(str.size) == str
        end

        def expect(str)
          skip_ws
          @ss.scan(Regexp.new(Regexp.escape(str))) or error("'#{str}' expected")
        end

        def error(msg)
          line = @ss.string.byteslice(0, @ss.pos).count("\n") + 1
          near = @ss.peek(40).inspect
          raise ParseError, "#{msg} (near line #{line}: #{near})"
        end
      end

      # ---------------------------------------------------------------------------
      # Extraction
      # ---------------------------------------------------------------------------
      class Extractor
        Row = Struct.new(:graph_name, :subject, :predicate, :object)

        attr_reader :prefixes

        def initialize(path)
          @index = Hash.new { |h, k| h[k] = Hash.new { |h2, k2| h2[k2] = [] } } # subject => { pred_iri => [obj] }
          @named_graphs = [] # [[graph_node, name_term], ...]
          target_iris = TARGET_PREDICATES.values.to_set

          parser = Reader.new(File.read(path, encoding: 'UTF-8'))
          parser.each_triple do |s, p, o|
            if p.value == SD_NAME
              @named_graphs << [s, o]
            elsif target_iris.include?(p.value)
              @index[s][p.value] << o
            end
          end
          @prefixes = parser.prefixes
        end

        # sd:name value => array of target triples under that graph
        def extract(names_filter = nil)
          result = {}
          @named_graphs.sort_by { |_, name| name.value }.each do |graph_node, name|
            next if names_filter && !names_filter.include?(name.value)

            (result[name] ||= []).concat(collect(graph_node, name))
          end

          result
        end

        # Breadth-first traversal from graph_node, following target predicates only
        def collect(graph_node, name)
          rows = []
          visited = Set[graph_node]
          queue = [graph_node]
          until queue.empty?
            node = queue.shift
            preds = @index.fetch(node, nil) or next

            TARGET_PREDICATES.each_value do |pred|
              preds.fetch(pred, nil)&.each do |obj|
                rows << Row.new(name, node, pred, obj)
                if obj.node? && @index.key?(obj) && visited.add?(obj)
                  queue << obj
                end
              end
            end
          end
          order = TARGET_PREDICATES.values.each_with_index.to_h
          rows.uniq.sort_by { |r| [order[r.predicate], r.subject.value, r.object.value] }
        end

        # Proc that shortens an IRI to a prefixed name (longest namespace match)
        def compactor
          @compactor ||= begin
                           pairs = @prefixes.sort_by { |_, ns| -ns.size }
                           lambda do |iri|
                             prefix, ns = pairs.find { |_, n| iri.start_with?(n) && iri.size > n.size }
                             local = prefix && iri[ns.size..]
                             if local&.match?(/\A[\p{L}\p{N}_][\p{L}\p{N}_\-]*\z/)
                               "#{prefix}:#{local}"
                             else
                               "<#{iri}>"
                             end
                           end
                         end
        end
      end

      # ---------------------------------------------------------------------------
      # Output
      # ---------------------------------------------------------------------------
      module Writer
        PRED_LABEL = TARGET_PREDICATES.invert.freeze

        module_function

        def hash(result, compactor)
          fmt = ->(t) { t.iri? && !compactor ? t.value : t.to_display(compactor) }
          result.to_h do |name, rows|
            # by_pred = TARGET_PREDICATES.keys.to_h { |label| [label, []] }
            by_pred = PRED_LABEL.keys.to_h { |label| [label, []] }
            rows.each do |r|
              # by_pred[PRED_LABEL[r.predicate]] << { "subject" => fmt.(r.subject), "object" => fmt.(r.object) }
              by_pred[r.predicate] << { "subject" => fmt.(r.subject), "object" => fmt.(r.object) }
            end
            [name.value, by_pred]
          end
        end

        def tsv(result, io, compactor)
          fmt = ->(t) { t.iri? && !compactor ? t.value : t.to_display(compactor) }
          io.puts %w[sd_name subject predicate object].join("\t")
          result.each do |name, rows|
            rows.each do |r|
              io.puts [name.value, fmt.(r.subject), PRED_LABEL[r.predicate], fmt.(r.object)].join("\t")
            end
          end
        end

        def json(result, io, compactor)
          fmt = ->(t) { t.iri? && !compactor ? t.value : t.to_display(compactor) }
          # data = result.to_h do |name, rows|
          #   by_pred = TARGET_PREDICATES.keys.to_h { |label| [label, []] }
          #   rows.each do |r|
          #     by_pred[PRED_LABEL[r.predicate]] << { "subject" => fmt.(r.subject), "object" => fmt.(r.object) }
          #   end
          #   [name.value, by_pred]
          # end
          data = hash(result, compactor)
          io.puts JSON.pretty_generate(data)
        end

        def summary(result, io)
          io.puts "sd:name の数: #{result.size}"
          result.each do |name, rows|
            counts = rows.group_by(&:predicate).transform_values(&:size)
            detail = TARGET_PREDICATES.map { |label, iri| "#{label}=#{counts.fetch(iri, 0)}" }.join(" ")
            io.puts "#{name.value}\t#{rows.size}\t#{detail}"
          end
        end
      end

      def self.main(argv)
        opts = { format: "tsv", compact: false, output: nil, names: nil }
        parser = OptionParser.new do |o|
          o.banner = "Usage: ruby #{File.basename($PROGRAM_NAME)} [options] FILE.ttl"
          o.on("-f", "--format FORMAT", %w[tsv json summary], "Output format: tsv (default) / json / summary") { |v| opts[:format] = v }
          o.on("-c", "--compact", "Print IRIs as prefixed names (e.g. void:class)") { opts[:compact] = true }
          o.on("-o", "--output FILE", "Output file (default: stdout)") { |v| opts[:output] = v }
          o.on("-n", "--name IRI", "Restrict to the given sd:name (may be repeated)") { |v| (opts[:names] ||= Set.new) << v }
          o.on("-h", "--help", "Show this help") { puts o; exit }
        end
        files = parser.parse(argv)
        abort(parser.to_s) unless files.size == 1

        extractor = Extractor.new(files.first)
        result = extractor.extract(opts[:names])
        warn "Warning: no matching sd:name found" if result.empty?
        compactor = opts[:compact] ? extractor.compactor : nil

        out = opts[:output] ? File.open(opts[:output], "w") : $stdout
        begin
          case opts[:format]
          when "json"    then Writer.json(result, out, compactor)
          when "summary" then Writer.summary(result, out)
          else                Writer.tsv(result, out, compactor)
          end
        ensure
          out.close if opts[:output]
        end
      rescue Reader::ParseError => e
        abort "Failed to parse Turtle: #{e.message}"
      rescue Errno::ENOENT => e
        abort e.message
      end
    end
  end
end
