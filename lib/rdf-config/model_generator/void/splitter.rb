# frozen_string_literal: true

class RDFConfig
  class ModelGenerator
    class Void
      module VoidSplitter
        RDF_TYPE = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
        RDF_NS   = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#'
        XSD      = 'http://www.w3.org/2001/XMLSchema#'
        VOID     = 'http://rdfs.org/ns/void#'
        SD       = 'http://www.w3.org/ns/sparql-service-description#'

        NAMED_GRAPH_TYPES = [VOID + 'Dataset', SD + 'Graph', SD + 'NamedGraph'].freeze
        SD_NAME    = SD + 'name'
        SD_SERVICE = SD + 'Service'

        # kind: :iri / :bnode / :literal
        Term = Struct.new(:kind, :value, :datatype, :lang) do
          def iri?     = kind == :iri
          def bnode?   = kind == :bnode
          def literal? = kind == :literal
          def node?    = kind != :literal
        end

        class ParseError < StandardError; end

        class TurtleParser
          PN_CHARS_BASE = '[A-Za-z\u00C0-\u00D6\u00D8-\u00F6\u00F8-\u02FF\u0370-\u037D\u037F-\u1FFF\u200C-\u200D\u2070-\u218F\u2C00-\u2FEF\u3001-\uD7FF\uF900-\uFDCF\uFDF0-\uFFFD\u{10000}-\u{EFFFF}]'
          PN_CHARS_U    = "(?:#{PN_CHARS_BASE}|_)"
          PN_CHARS      = "(?:#{PN_CHARS_U}|-|[0-9]|\u00B7|[\u0300-\u036F]|[\u203F-\u2040])"
          PN_PREFIX     = "#{PN_CHARS_BASE}(?:(?:#{PN_CHARS}|\\.)*#{PN_CHARS})?"
          PLX           = '(?:%[0-9A-Fa-f]{2}|\\\\[_~.\-!$&\'()*+,;=/?#@%])'
          PN_LOCAL      = "(?:#{PN_CHARS_U}|:|[0-9]|#{PLX})(?:(?:#{PN_CHARS}|\\.|:|#{PLX})*(?:#{PN_CHARS}|:|#{PLX}))?"

          RE_WS        = /(?:\s+|#[^\n]*)+/
          RE_IRIREF    = /<([^<>"{}|^`\\\x00-\x20]*(?:\\u\h{4}|\\U\h{8}|[^<>"{}|^`\\\x00-\x20])*)>/
          RE_PNAME     = /(#{PN_PREFIX})?:(#{PN_LOCAL})?/o
          RE_BNODE     = /_:((?:#{PN_CHARS_U}|[0-9])(?:(?:#{PN_CHARS}|\.)*#{PN_CHARS})?)/o
          RE_LONG_DQ   = /"""((?:(?:"|"")?(?:[^"\\]|\\.))*)"""/m
          RE_LONG_SQ   = /'''((?:(?:'|'')?(?:[^'\\]|\\.))*)'''/m
          RE_SHORT_DQ  = /"((?:[^"\\\n\r]|\\.)*)"/
          RE_SHORT_SQ  = /'((?:[^'\\\n\r]|\\.)*)'/
          RE_LANG      = /@([a-zA-Z]+(?:-[a-zA-Z0-9]+)*)/
          RE_DOUBLE    = /[+-]?(?:\d+\.\d*[eE][+-]?\d+|\.\d+[eE][+-]?\d+|\d+[eE][+-]?\d+)/
          RE_DECIMAL   = /[+-]?\d*\.\d+/
          RE_INTEGER   = /[+-]?\d+/

          ECHAR = { 't' => "\t", 'b' => "\b", 'n' => "\n", 'r' => "\r", 'f' => "\f",
                    '"' => '"', "'" => "'", '\\' => '\\' }.freeze

          attr_reader :prefixes, :triples

          def initialize(text)
            @s = StringScanner.new(text)
            @prefixes = {}
            @base = nil
            @bnode_seq = 0
            @triples = []
          end

          def parse
            loop do
              skip_ws
              break if @s.eos?
              statement
            end
            self
          end

          private

          def statement
            if @s.scan(/@prefix\b/)
              prefix_decl
              expect('.')
            elsif @s.scan(/@base\b/)
              skip_ws
              @base = iriref
              expect('.')
            elsif @s.check(/PREFIX\s/i) && @s.scan(/PREFIX/i)
              prefix_decl
            elsif @s.check(/BASE\s/i) && @s.scan(/BASE/i)
              skip_ws
              @base = iriref
            else
              triples_stmt
              expect('.')
            end
          end

          def prefix_decl
            skip_ws
            @s.scan(/(#{PN_PREFIX})?:/o) or error('prefix name expected')
            name = @s[1] || ''
            skip_ws
            @prefixes[name] = iriref
          end

          def triples_stmt
            skip_ws
            if @s.peek(1) == '['
              subj = blank_node_property_list
              skip_ws
              predicate_object_list(subj) unless @s.peek(1) == '.'
            else
              subj = subject_term
              predicate_object_list(subj)
            end
          end

          def subject_term
            skip_ws
            case @s.peek(1)
            when '<' then Term.new(:iri, iriref)
            when '(' then collection
            when '_' then bnode_label
            else Term.new(:iri, pname)
            end
          end

          def predicate_object_list(subj)
            loop do
              skip_ws
              pred = verb
              object_list(subj, pred)
              skip_ws
              break unless @s.scan(/;/)
              # 連続する ';' や末尾の ';' を許容
              loop do
                skip_ws
                break unless @s.scan(/;/)
              end
              skip_ws
              break if ['.', ']', '}'].include?(@s.peek(1)) || @s.eos?
            end
          end

          def verb
            if @s.scan(/a(?=[\s<\["'(_:]|$)/)
              Term.new(:iri, RDF_TYPE)
            elsif @s.peek(1) == '<'
              Term.new(:iri, iriref)
            else
              Term.new(:iri, pname)
            end
          end

          def object_list(subj, pred)
            loop do
              skip_ws
              @triples << [subj, pred, object_term]
              skip_ws
              break unless @s.scan(/,/)
            end
          end

          def object_term
            skip_ws
            c = @s.peek(1)
            case c
            when '<' then Term.new(:iri, iriref)
            when '[' then blank_node_property_list
            when '(' then collection
            when '"', "'" then rdf_literal
            when '_' then bnode_label
            else
              if (lit = numeric_or_boolean)
                lit
              else
                Term.new(:iri, pname)
              end
            end
          end

          def numeric_or_boolean
            if @s.scan(RE_DOUBLE)
              Term.new(:literal, @s.matched, XSD + 'double')
            elsif @s.scan(RE_DECIMAL)
              Term.new(:literal, @s.matched, XSD + 'decimal')
            elsif @s.scan(RE_INTEGER)
              Term.new(:literal, @s.matched, XSD + 'integer')
            elsif @s.scan(/(true|false)(?![\w:\-])/)
              Term.new(:literal, @s.matched, XSD + 'boolean')
            end
          end

          def rdf_literal
            raw = if @s.scan(RE_LONG_DQ) || @s.scan(RE_LONG_SQ) || @s.scan(RE_SHORT_DQ) || @s.scan(RE_SHORT_SQ)
                    @s[1]
                  else
                    error('literal expected')
                  end
            value = unescape_string(raw)
            if @s.scan(RE_LANG)
              Term.new(:literal, value, nil, @s[1])
            elsif @s.scan(/\^\^/)
              dt = @s.peek(1) == '<' ? iriref : pname
              Term.new(:literal, value, dt)
            else
              Term.new(:literal, value)
            end
          end

          def blank_node_property_list
            expect('[')
            node = new_bnode
            skip_ws
            predicate_object_list(node) unless @s.peek(1) == ']'
            expect(']')
            node
          end

          def collection
            expect('(')
            items = []
            loop do
              skip_ws
              break if @s.scan(/\)/)
              error('unterminated collection') if @s.eos?
              items << object_term
            end
            nil_term = Term.new(:iri, RDF_NS + 'nil')
            return nil_term if items.empty?

            head = new_bnode
            cur = head
            items.each_with_index do |item, i|
              @triples << [cur, Term.new(:iri, RDF_NS + 'first'), item]
              nxt = i == items.size - 1 ? nil_term : new_bnode
              @triples << [cur, Term.new(:iri, RDF_NS + 'rest'), nxt]
              cur = nxt
            end
            head
          end

          def bnode_label
            @s.scan(RE_BNODE) or error('blank node label expected')
            Term.new(:bnode, @s[1])
          end

          def new_bnode
            @bnode_seq += 1
            Term.new(:bnode, "genid#{@bnode_seq}")
          end

          def iriref
            @s.scan(RE_IRIREF) or error('IRI expected')
            iri = unescape_uchar(@s[1])
            resolve(iri)
          end

          def pname
            @s.scan(RE_PNAME) or error('prefixed name expected')
            prefix = @s[1] || ''
            local  = @s[2] || ''
            ns = @prefixes[prefix] or error("undefined prefix '#{prefix}:'")
            ns + local.gsub(/\\([_~.\-!$&'()*+,;=\/?#@%])/, '\1')
          end

          def resolve(iri)
            return iri if @base.nil? || iri.match?(/\A[A-Za-z][A-Za-z0-9+.\-]*:/)
            require 'uri'
            URI.join(@base, iri).to_s
          end

          def unescape_uchar(str)
            str.gsub(/\\u(\h{4})|\\U(\h{8})/) { [($1 || $2).hex].pack('U') }
          end

          def unescape_string(str)
            str.gsub(/\\(?:u(\h{4})|U(\h{8})|(.))/m) do
              if $1 || $2
                [($1 || $2).hex].pack('U')
              else
                ECHAR[$3] or error("invalid escape \\#{$3}")
              end
            end
          end

          def skip_ws
            @s.scan(RE_WS)
          end

          def expect(tok)
            skip_ws
            @s.scan(Regexp.new(Regexp.escape(tok))) or error("'#{tok}' expected")
          end

          def error(msg)
            consumed = @s.string.byteslice(0, @s.pos)
            line = consumed.count("\n") + 1
            near = @s.peek(40).inspect
            raise ParseError, "#{msg} at line #{line} near #{near}"
          end
        end

        class TurtleWriter
          LOCAL_OK = /\A(?:#{TurtleParser::PN_CHARS_U}|:|[0-9])(?:(?:#{TurtleParser::PN_CHARS}|\.|:)*(?:#{TurtleParser::PN_CHARS}|:))?\z/o

          def initialize(prefixes)
            @prefixes = prefixes
            @ns_sorted = prefixes.sort_by { |_, ns| -ns.length }
            @cache = {}
          end

          def write(io, subjects, index)
            @prefixes.each { |name, ns| io << "@prefix #{name}: <#{ns}> .\n" }
            io << "\n"
            subjects.each do |subj|
              po = index[subj]
              next if po.nil? || po.empty?
              io << format_subject_block(subj, po) << "\n\n"
            end
          end

          private

          def format_subject_block(subj, po)
            grouped = {}
            po.each { |p, o| (grouped[p] ||= []) << o }
            preds = grouped.keys.sort_by { |p| [p.value == RDF_TYPE ? 0 : 1, p.value] }

            lines = preds.map do |p|
              pstr = p.value == RDF_TYPE ? 'a' : term(p)
              objs = grouped[p].uniq.map { |o| term(o) }
              "#{pstr} #{objs.join(",\n        ")}"
            end
            "#{term(subj)} #{lines.join(" ;\n    ")} ."
          end

          def term(t)
            case t.kind
            when :iri   then compact(t.value)
            when :bnode then "_:#{t.value}"
            else literal(t)
            end
          end

          def compact(iri)
            @cache[iri] ||= begin
                              hit = @ns_sorted.find { |_, ns| iri.start_with?(ns) && LOCAL_OK.match?(iri[ns.length..]) }
                              hit ? "#{hit[0]}:#{iri[hit[1].length..]}" : "<#{escape_iri(iri)}>"
                            end
          end

          def escape_iri(iri)
            iri.gsub(/[\x00-\x20<>"{}|^`\\]/) { |c| format('\\u%04X', c.ord) }
          end

          def literal(t)
            v = t.value
            case t.datatype
            when XSD + 'integer' then return v if v.match?(/\A[+-]?\d+\z/)
            when XSD + 'decimal' then return v if v.match?(/\A[+-]?\d*\.\d+\z/)
            when XSD + 'double'  then return v if v.match?(TurtleParser::RE_DOUBLE) && v == v[TurtleParser::RE_DOUBLE]
            when XSD + 'boolean' then return v if %w[true false].include?(v)
            end
            s = quote(v)
            if t.lang then "#{s}@#{t.lang}"
            elsif t.datatype then "#{s}^^#{compact(t.datatype)}"
            else s
            end
          end

          def quote(v)
            if v.include?("\n")
              esc = v.gsub('\\', '\\\\\\\\').gsub('"""', '\\"\\"\\"')
              esc = esc.sub(/"\z/, '\\"')
              %("""#{esc}""")
            else
              esc = v.gsub(/[\\"\r\t]/) { |c| { '\\' => '\\\\', '"' => '\\"', "\r" => '\\r', "\t" => '\\t' }[c] }
              %("#{esc}")
            end
          end
        end

        class Splitter
          def initialize(void_path:, mapping_dir:, out_dir:, out_name: '%s.ttl', verbose: true)
            @void_path = void_path
            @mapping_dir = mapping_dir
            @out_dir = out_dir
            @out_name = out_name
            @verbose = verbose
          end

          def run
            parser = TurtleParser.new(File.read(@void_path, encoding: 'UTF-8')).parse
            @prefixes = parser.prefixes
            build_index(parser.triples)

            find_named_graphs

            mapping = load_mapping

            @header_nodes = reachable(service_roots, stop_at: @all_graph_nodes)
            report_orphans

            writer = TurtleWriter.new(@prefixes)
            FileUtils.mkdir_p(@out_dir)
            used_graphs = Set.new
            missing = Hash.new { |h, k| h[k] = [] }

            mapping.each do |dataset, graph_iris|
              nodes = Set.new
              graph_iris.each do |g|
                if @graph_nodes.key?(g)
                  nodes.merge(@graph_nodes[g])
                  used_graphs << g
                else
                  missing[dataset] << g
                end
              end

              if nodes.empty?
                warn "[WARN] #{dataset}: Skipping output because no matching graph was found in the VoID description"
                next
              end

              write_dataset(writer, dataset, nodes)
            end

            report(missing, used_graphs, mapping)
          end

          private

          def build_index(triples)
            @index = {}
            triples.each { |s, p, o| (@index[s] ||= []) << [p, o] }
          end

          def types_of(subj)
            (@index[subj] || []).filter_map { |p, o| o.value if p.value == RDF_TYPE }
          end

          def find_named_graphs
            @graph_nodes = Hash.new { |h, k| h[k] = [] } # graph IRI => [Term, ...]
            @index.each do |subj, po|
              types = types_of(subj)
              next unless NAMED_GRAPH_TYPES.all? { |t| types.include?(t) }

              po.each { |p, o| @graph_nodes[o.value] << subj if p.value == SD_NAME && o.iri? }
            end
            @all_graph_nodes = @graph_nodes.values.flatten.to_set
          end

          def service_roots
            @index.keys.select { |s| types_of(s).include?(SD_SERVICE) }
          end

          def reachable(start, stop_at: Set.new)
            seen = Set.new
            queue = start.to_a.dup
            until queue.empty?
              n = queue.shift
              next if seen.include?(n) || !@index.key?(n)

              seen << n
              @index[n].each do |_, o|
                next unless o.node?
                next if stop_at.include?(o) || seen.include?(o)

                queue << o
              end
            end
            seen
          end

          def load_mapping
            files = Dir.glob(File.join(@mapping_dir, '*', 'graph.tsv')).sort
            raise "graph.tsv not found: #{@mapping_dir}/*/graph.tsv" if files.empty?

            files.to_h do |path|
              dataset = File.basename(File.dirname(path))
              iris = File.readlines(path, chomp: true, encoding: 'bom|utf-8')
                         .drop(1)
                         .filter_map do |line|
                col = line.sub(/\r\z/, '').split("\t")[1]
                next if col.nil?

                iri = col.strip.delete_prefix('<').delete_suffix('>')
                iri.empty? ? nil : iri
              end
              [dataset, iris.uniq]
            end
          end

          def write_dataset(writer, dataset, graph_nodes)
            body = reachable(graph_nodes)
            keep = @header_nodes | body

            index = @index.select { |s, _| keep.include?(s) }.transform_values do |po|
              po.reject { |_, o| @all_graph_nodes.include?(o) && !graph_nodes.include?(o) }
            end

            path = File.join(@out_dir, format(@out_name, dataset))
            FileUtils.mkdir_p(File.dirname(path))
            File.open(path, 'w:UTF-8') { |io| writer.write(io, index.keys, index) }
            log format('  %-40s graphs=%3d subjects=%6d -> %s', dataset, graph_nodes.size, keep.size, path)
          end

          def report_orphans
            covered = @header_nodes | reachable(@all_graph_nodes)
            orphans = @index.keys.reject { |s| covered.include?(s) }
            return if orphans.empty?

            warn "[WARN] Found #{orphans.size} unreferenced subjects (excluded from output)"
          end

          def report(missing, used_graphs, mapping)
            missing.each do |dataset, iris|
              warn "[WARN] #{dataset}: #{iris.size} graphs found in graph.tsv but not in VoID"
              iris.each { |g| warn "         #{g}" }
            end

            unmapped = @graph_nodes.keys.reject { |g| used_graphs.include?(g) }
            unless unmapped.empty?
              warn "[WARN] #{unmapped.size} graphs do not belong to any dataset (excluded from output)"
              unmapped.sort.each { |g| warn "         #{g}" }
            end

            owners = Hash.new { |h, k| h[k] = [] }
            mapping.each { |ds, iris| iris.each { |g| owners[g] << ds } }
            owners.select { |_, ds| ds.size > 1 }.each do |g, ds|
              warn "[INFO] Graphs belonging to multiple datasets: #{g} (#{ds.join(', ')})"
            end
          end

          def log(msg)
            $stderr.puts msg if @verbose
          end
        end
      end
    end
  end
end
