# frozen_string_literal: true

require 'tempfile'

module EdiScanner
  # One 832 file can hold several catalogs (ST to SE), such as one per customer.
  # This gives each catalog a file of its own, so it can be read like any other 832.
  class CatalogSplitter
    def initialize(file_path)
      @file_path = file_path
      separators = Sniffer.detect(file_path)
      @element_separator = separators[:element_separator]
      @segment_separator = separators[:segment_separator]
    end

    def each(&)
      return yield(@file_path) if segments.select { |segment| catalog?(segment) }.first(2).size < 2

      # The customer can be in the ISA or GS, so each catalog gets the ones it was sent in.
      interchange = group = []
      sections.each do |section|
        if starts_with?(section.first, 'ISA')
          interchange = section
        elsif starts_with?(section.first, 'GS')
          group = section
        elsif catalog?(section.first)
          with_file([*interchange, *group, *section], &)
        end
      end
    end

    private

    # Lazy, so only one catalog is in memory at a time.
    def segments
      File.foreach(@file_path, @segment_separator, mode: 'rb').lazy
    end

    # A section is an ISA, a GS or an ST with the segments after it.
    def sections
      segments.slice_before { |segment| %w[ISA GS ST].any? { |id| starts_with?(segment, id) } }
    end

    def catalog?(segment)
      starts_with?(segment, "ST#{@element_separator}832")
    end

    # A file can have a newline after every segment separator.
    def starts_with?(segment, text)
      segment.lstrip.start_with?("#{text}#{@element_separator}")
    end

    def with_file(segments)
      Tempfile.create(['catalog', '.edi'], binmode: true) do |file|
        file.write(*segments)
        file.close
        yield file.path
      end
    end
  end
end
