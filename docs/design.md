# Code design

Every EDI type is one small file that is almost only data. One shared parser does the work.

The shortest complete example is `lib/edi_scanner/acknowledgement_855.rb`. The gem also still has [an older way to read an 832](#the-older-832-engine), which no new code follows.

## The parts

| Part | Its one job | Design | It uses |
| --- | --- | --- | --- |
| A type, such as `invoice_810.rb` | Say where each field is | Data, not code | `base/parser.rb` |
| `base/parser.rb` | Walk one document, read its fields, convert the values | One shared way of reading. A type may replace one step of it | The other files in `base/` |
| `base/envelope.rb` | Open the file, split it into documents, check counts and control numbers | A stream: each line is read, used and forgotten | `sniffer.rb`, `defaults.rb` |
| `base/overrides.rb` | Check an application's rules and put them in place of the defaults | Check first, then replace whole rules. The defaults never change | The envelope's pattern for a segment ID |
| `base/result.rb` | The shape of what comes back | `Data` objects that hold plain hashes. A streamed document asks the parser for its next item | Nothing |
| `parse_error.rb` | Say what is wrong, and on which line | Problems are collected, not raised | Nothing |

The arrows go one way: `base/` never names a type, and a type never uses another type. Of these parts, only the envelope opens a file or knows about separators.

## How a file is read

1. The envelope opens the file and finds the separators. It goes through the documents, and in each document through its segments.
2. The parser puts each segment in a part of the document: the header, an item or the summary. Before the first item is the header. A summary segment ends the items.
3. For each segment, it fills the fields whose rule names that segment. The first value found wins.
4. No segment is kept. What has to be known at the end, such as how many there were, is counted on the way.

| Method | Gives the application | Keeps in memory |
| --- | --- | --- |
| `parse` | Every document at once | The values of all documents. For small files |
| `each_document` | Each document when it ends, already checked | The values of one document |
| `each_document` with `stream: true` | Each document when its header is complete. Its items are read when the application asks for them, and its problems are known after the last one | One item. For an 856, the same as `each_item` |
| `each_item` | Each item when the next one starts. The problems come at the end | One item. An 856 also keeps its orders, its boxes and the number of each level, because a later line can refer to them |

## DEFAULTS

Each type has one frozen hash with everything about where a field is. These keys describe the type, and an application can't change them:

| Key | Meaning |
| --- | --- |
| `document_type` | The number in `ST`, such as `'855'` |
| `first_segment` | The segment after `ST`, such as `BIG`. When it comes again, the document ends there, because the lines between two documents are lost |
| `item_segment` | The segment that starts an item |
| `summary_segments` | The segments that end the items |
| `codes_start` | For a segment with pairs of a code and a value: the place of the first pair |
| `lists` | Which part holds which repeated section, such as the charges of an item. Outside a part that is listed, a repeated section goes to the summary. `{}` when nothing repeats |
| `levels` | Only for a repeated section that owns the lines after it: the segment that `starts` it, and the segments that it `holds`. Any other segment ends it |

Every other key is a section: `header`, `item`, `summary`, or a part that repeats, such as `charge`. A repeated part is read from one segment, unless it has a level. For example, a reference number in a catalog's header belongs to the company above it:

```ruby
lists: { header: { parties: :party } },
levels: { party: { starts: 'N1', holds: %w[N2 N3 N4 REF PER] } }
```

A line that a level holds can still fill a field of the header or the item too. A part inside a level can have lists and a level of its own.

A section holds one rule per field:

| Option | Meaning |
| --- | --- |
| `segment` | The segment to read. Only a header field can also be in the `ISA` or `GS` |
| `index` | The place of the value, from 1 |
| `after_qualifier` | Instead of `index`: the code before the value. In a list, the first one with a value wins |
| `qualifier` | Read the segment only if this `value` is at this `index`. In a list of qualifiers, all must match. In a list of values, any may match |
| `type` | None for an identifier. Or `:text` for a name, `:decimal`, `:integer`, `:date` (`20270131`), or `:cents`, for an amount without its decimal point |

- **Choosing the fields:** add one only if real files have it and an application needs it. Give it the name that the other types use for the same thing. Never guess what a code means. Ask.
- **Choosing a default:** use what is right for most real files. When vendors disagree, a missing value is better than a wrong one, and the application sends its own rule.
- **Every code:** an item also returns all its `codes`, because vendors differ in which one is their item number.
- **Count:** a summary field named `line_count` is compared with the number of items, as long as it is a number.

An application can replace the rule of any field. It can't add a field. Its rule can also have a `transform`, a proc that makes the value from the text. And it can say that an item's field is `required`, to get an error on each item without it. `DEFAULTS` never has these two, because a type says what the file says, not what an application needs.

## What every type promises

- The same three methods, `parse`, `each_document` and `each_item`, and no others.
- Memory doesn't grow with the number of lines, except for the values that the application asked for and the problems found.
- Every document has `position`, `control_number`, `header`, `items`, `summary`, `errors` and `success?`.
- A value that isn't in the file is `nil`. One that can't be read is `nil` and has an error. Only a name keeps its readable part, if it has one, without an error.
- A value never goes to a place where it may not belong. After a line whose start is damaged, nothing is read until the next item or the summary, and there is an error. What is missing stays `nil`.
- Quantities and amounts are `BigDecimal`, never `Float`. Identifiers are text, so leading zeros stay.
- Every line is kept, also a repeated one or one with quantity 0. Nothing is merged or dropped quietly.
- Each item has the `errors` in its own lines. They are in the document's `errors` too.
- A problem in the file is reported, not raised. Only a file that can't be opened, or that holds nothing but other types, raises.
- A rule that can't work raises in `new`, before any file is read.

## When a type needs its own code

Only when the file itself numbers its levels, as the `HL` segments of an 856 do for its orders, boxes and items. Then the type replaces `build_document`, and no other shared method. It asks `readable_section` about each line first, and ends each item with `finish_item`.

Lines that only belong to the line above them need no code, just `levels`.

## Add a type

1. Look at real files. Write down where each field is, and where vendors differ.
2. Copy `acknowledgement_855.rb` to `<name>_<type>.rb`, and change `DEFAULTS`.
3. Require it in `lib/edi_scanner.rb`. If it has an error type of its own, add that to `ParseError::TYPES`.
4. Add `test/<name>_<type>_test.rb` with made-up data. Test every field, a replaced rule, a cut-off file, a wrong count and a value that can't be read.
5. Describe it in `README.md`: the table of classes, an example, and its fields. The example reads a made-up file in `test/fixtures`. Add a line to `CHANGELOG.md`, and the type to the gem's description.

`test/parser_contract_test.rb` checks the shape of every type by itself, and `test/readme_test.rb` runs the README's examples. The job of each part and the direction of the arrows are checked in review.

## The older 832 engine

`Catalog832` follows this page. `EdiScanner.parse`, `each`, `extract_metadata` and `analyze` are older, and read an 832 with an engine of their own: `engine.rb`, `field.rb`, `definition.rb`, `metadata_extractor.rb` and `analyzer.rb`. They stay for the applications that call them, and get fixes only.

## What we chose not to do

| Not this | Because |
| --- | --- |
| Describe the full X12 standard | We need about 20 fields per type |
| A registry that finds the parser for a file | The application knows which type it has |
| Generated methods, such as `invoice.total` | Replacing a field needs plain data, and generated methods are hard to follow |
| A type that inherits from another type | A change in one would change the other |
| Describe the numbered levels of an 856 as rules | No other type has them |
| Interfaces for other kinds of input | There is one kind: a file |
