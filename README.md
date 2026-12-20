# sioyek-ask

Select text in a PDF in [Sioyek](https://github.com/ahrm/sioyek), press a key, and ask Claude about it.
Each PDF gets one readme that holds its context and every question you've asked, so later
questions build on earlier ones.

This is an independent add-on for macOS. It isn't affiliated with Sioyek or Anthropic.

## How it works

1. Select text and press `Ctrl+A` or `Cmd+A`. A small window opens beside Sioyek.
2. Type a question and press Return. Ask follow-ups in the same window, or press Esc to close it.

The first question about `paper.pdf` creates `paper.readme.md` in the same folder:

```markdown
# Paper title

## Context
Summary, key terms and outline, written by Claude

## Questions

### Q2 · p. 12 · builds on Q1

> the text you selected

**You:** why does this assume no transaction costs?

**Claude:** As in Q1, ...
```

Every question sends the whole readme, your selection and the pages around it. You can edit the
readme: the tool only adds to the end of it, and your notes become context for the next question.
The PDF is never modified.

## Requirements

- macOS 12 or later
- Sioyek 2.0
- Xcode Command Line Tools (`xcode-select --install`), for `clang` and `/usr/bin/python3`
- [Claude Code](https://claude.com/claude-code), installed and signed in

It has been tested on macOS 15 with an Apple silicon Mac.

## Install

```bash
git clone https://github.com/DKER2/sioyek-ask.git
cd sioyek-ask
./install.sh
```

Then restart Sioyek. The installer builds the window, copies everything to `~/.config/sioyek/ask/`,
and adds one line each to `prefs_user.config` and `keys_user.config` in `~/.config/sioyek/`.
Your existing settings are kept.

To change the shortcut, edit the `_ask_claude` line in `keys_user.config`.

To uninstall, delete the `_ask_claude` line from both files and remove `~/.config/sioyek/ask/`.

## Privacy and usage

Your selection, question, readme and nearby pages are sent to Claude through your own Claude Code
login. The first question about a PDF also sends its text, to write the summary. This counts toward
your usage. Claude runs with no tools and no saved session.

## Limits

- Scanned PDFs without a text layer get no summary, and Claude can't see their pages.
- For very long books, the summary covers only about the first 600,000 characters. The readme says
  so when that happens.
- If you move or rename a PDF, move or rename its readme too.
- Math is written in Unicode, not rendered LaTeX.

## Development

| File | Purpose |
| --- | --- |
| `ask_core.py` | Readme format, prompts, and running `claude` |
| `AskWindow.m` | Native window and PDF text extraction |
| `window.html` | Window contents |
| `install.sh` | Builds, installs, and connects it to Sioyek |

Run the tests, which use a stand-in for Claude:

```bash
/usr/bin/python3 test_ask_core.py
```

## License

[MIT](LICENSE)
