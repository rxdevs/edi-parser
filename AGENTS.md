# AGENTS.md

`edi_scanner` is a Ruby gem that reads EDI files and returns plain Ruby data. It says what the file says. It doesn't save data, know vendors or decide what a value means.

- How the code is built, and how to add a type: [`docs/design.md`](docs/design.md). Read it before you change `lib/`.
- How applications use it: [`README.md`](README.md).

## Commands

- Tests and lint: `bundle exec rake`. It must pass before every commit.
- One test file: `bundle exec ruby -Ilib:test test/engine_test.rb`. Add `-n test_name` for one test.

## Which design for what

| You want to | Follow |
| --- | --- |
| Add an EDI type, or change one | One small file of data: a `DEFAULTS` hash on `Base::Parser`. No code of its own |
| Read lines that belong to the line above them | The same, with `levels` in `DEFAULTS`, as the 832 does |
| Read a type that numbers its levels | The same, and it replaces `build_document`, as the 856 does |
| Read a vendor's file that differs | No change here. The application sends its own rule for that field |
| Change how every type is read | `base/`, where each file has one job. Only when a real file needs it |
| Fix `EdiScanner.parse` or the other older 832 calls | Their own engine. Fixes only, and no type copies it |
| Save, match or judge data | Not in this gem. The application does that |

## How we write code

- Names are whole words that an application understands, such as `order_number`, not `bak03`. The same thing has the same name in every type.
- A parser keeps nothing from a file, so one parser can read many files.
- A comment says why, in one line. Public methods also say how to call them.
- Tests call only the public methods, and their names say what should happen.
- RuboCop decides the formatting.

## How we work

Adapted from [these guidelines](https://github.com/multica-ai/andrej-karpathy-skills/blob/main/CLAUDE.md).

**Think before you code**
- Say what you assume. If a request can mean two things, show both and ask. Don't pick one quietly.
- Look at real files before you decide where a field is. They are not in this repository. If you can't find them, ask.
- If there is a simpler way, say so, even if it isn't what was asked for.

**Keep it simple**
- Write the least code that solves the problem. Nothing for later: no extra feature, option or setting.
- No abstraction for something used once. No new dependency, registry or `define_method` in `lib/`.
- Don't handle what can't happen. A damaged or cut-off file does happen, so always handle that.
- If 200 lines could be 50, write it again.

**Change only what you must**
- Every changed line belongs to the request. Don't improve, reformat or refactor what is next to it.
- Follow the style of the file you are in.
- Remove what your own change left unused. If you see other dead code, mention it and leave it.

**Prove that it works**
- Decide first how you will know that it works, and check that before you say it's done.
- For a bug, write the test that fails first. For a new field or type, test a missing and an unreadable value too.
- For a refactoring, the tests pass before and after, and the output stays the same.

## Never

- **Never put real data in this public repository.** No real EDI file, pharmacy's details or vendor's name in code, tests, commits or pull requests. Tests use made-up data.
- **Never put text from a file in an error message.** It can hold personal data.
- **Never change what applications already get without asking.** That is a field's name, its type, the value it picks, an error or a public method.
