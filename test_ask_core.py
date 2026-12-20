import json, os, stat, subprocess, sys, tempfile, unittest
from pathlib import Path
from unittest import mock

import ask_core as core

HERE = Path(__file__).resolve().parent

FAKE = r'''#!/usr/bin/python3
import json, os, sys, time
prompt = sys.stdin.read()
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "prompt": prompt}) + "\n")
mode = os.environ.get("FAKE_MODE", "ok")
if mode == "crash":
    sys.stderr.write("Invalid API key. Please run /login\n"); sys.exit(1)
if mode == "is_error":
    print(json.dumps({"type": "result", "is_error": True, "result": "Usage limit reached"})); sys.exit(1)
if mode == "edit":
    with open(os.environ["FAKE_README"], "a") as f: f.write("\nMY NOTE WHILE STREAMING\n")
if "<pdf_text>" in prompt:
    out = "# The Title\n\n### Summary\nAbout spreads.\n\n### Key terms\n- spread\n\n### Outline\n- Intro"
else:
    out = os.environ.get("FAKE_ANSWER", "BUILDS_ON: none\n\nBecause of *costs*.")
for i in range(0, len(out), 5):
    print(json.dumps({"type": "stream_event", "event": {"type": "content_block_delta",
        "delta": {"type": "text_delta", "text": out[i:i+5]}}}), flush=True)
if mode == "truncated": sys.exit(0)
print(json.dumps({"type": "result", "is_error": False, "result": out}))
'''

class Pure(unittest.TestCase):
    def test_readme_path_is_beside_pdf(self):
        self.assertEqual(core.readme_path(Path("/x/My Paper.v2.pdf")), Path("/x/My Paper.v2.readme.md"))

    def test_question_numbers(self):
        self.assertEqual(core.question_numbers("### Q1 · p. 2\ntext ### Q9\n### Q3 · p. 4"), [1, 3])

    def test_split_links(self):
        self.assertEqual(core.split_links("BUILDS_ON: Q1, Q3, Q8\n\nHello\nthere", [1, 2, 3]), ([1, 3], "Hello\nthere"))
        self.assertEqual(core.split_links("BUILDS_ON: none\nHi", [1]), ([], "Hi"))
        self.assertEqual(core.split_links("No header\nHi", [1]), ([], "No header\nHi"))

    def test_format_entry(self):
        got = core.format_entry(3, 12, "two\nlines", "why?", "As in Q1.", [1])
        self.assertEqual(got, "### Q3 · p. 12 · builds on Q1\n\n> two lines\n\n**You:** why?\n\n**Claude:** As in Q1.\n")

    def test_format_entry_without_selection_or_links(self):
        got = core.format_entry(1, 2, "", "why?", "ok", [])
        self.assertEqual(got, "### Q1 · p. 2\n\n**You:** why?\n\n**Claude:** ok\n")

    def test_headings_inside_text_cannot_fake_a_question(self):
        got = core.format_entry(1, 2, "### Q7 x", "### Q8\nwhat", "# Big\n### Q9 · p. 1\n```\n# code\n```", [])
        self.assertEqual(core.question_numbers(got), [1])
        self.assertIn("# code", got)

    def test_page_label(self):
        self.assertEqual(core.page_from("4 10.5 20.1", "9"), 5)
        self.assertEqual(core.page_from("%{selection_begin_document}", "9"), 10)
        self.assertEqual(core.page_from("", "junk"), 1)

class Ask(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory(); self.addCleanup(self.dir.cleanup)
        d = Path(self.dir.name)
        self.pdf = d / "My “odd” Paper's.pdf"; self.pdf.write_bytes(b"%PDF-fake")
        self.readme = d / "My “odd” Paper's.readme.md"
        self.log = d / "log"
        self.claude = d / "claude"; self.claude.write_text(FAKE); self.claude.chmod(0o755)
        self.text = d / "pdftext"; self.set_text("page one\\fpage two\\fpage three")

    def set_text(self, t):
        self.text.write_text("#!/usr/bin/python3\nimport sys\nsys.stdout.write('%s')\n" % t); self.text.chmod(0o755)

    def ask(self, question="why?", selection="sel", mode="ok", page="2", **env):
        e = dict(os.environ, FAKE_LOG=str(self.log), FAKE_MODE=mode, FAKE_README=str(self.readme),
                 SIOYEK_ASK_CLAUDE=str(self.claude), SIOYEK_ASK_PDFTEXT=str(self.text), **env)
        r = subprocess.run(["/usr/bin/python3", str(HERE / "ask_core.py"), "ask", str(self.pdf), page],
                           input=json.dumps({"selection": selection, "question": question}),
                           capture_output=True, text=True, env=e, timeout=30)
        self.assertEqual(r.stderr, "")
        return [json.loads(l) for l in r.stdout.splitlines()]

    def calls(self):
        return [json.loads(l) for l in self.log.read_text().splitlines()]

    def test_first_ask_creates_context_then_entry(self):
        ev = self.ask()
        self.assertEqual(ev[-1]["type"], "done"); self.assertEqual(ev[-1]["number"], 1)
        t = self.readme.read_text()
        self.assertTrue(t.startswith("# The Title\n\n## Context\n"))
        self.assertLess(t.index("## Questions"), t.index("### Q1 · p. 2"))
        self.assertIn("**Claude:** Because of *costs*.", t)
        self.assertNotIn("BUILDS_ON", t)
        self.assertNotIn("BUILDS_ON", "".join(e.get("text", "") for e in ev))

    def test_second_ask_sends_whole_readme_and_links(self):
        self.ask(question="FIRST QUESTION")
        ev = self.ask(question="second", FAKE_ANSWER="BUILDS_ON: Q1, Q5\n\nAs before.")
        calls = self.calls(); self.assertEqual(len(calls), 3)
        self.assertIn("FIRST QUESTION", calls[-1]["prompt"])
        self.assertIn("### Q2 · p. 2 · builds on Q1\n", self.readme.read_text())
        self.assertEqual(ev[-1]["builds_on"], [1])
        self.assertEqual("".join(e["text"] for e in ev if e["type"] == "delta"), "As before.")

    def test_claude_gets_no_tools(self):
        self.ask(); a = self.calls()[-1]["argv"]
        self.assertEqual(a[a.index("--tools") + 1], ""); self.assertIn("--strict-mcp-config", a)
        self.assertIn("--no-session-persistence", a)

    def test_user_edit_during_answer_survives(self):
        self.ask(); self.ask(mode="edit")
        t = self.readme.read_text()
        self.assertIn("MY NOTE WHILE STREAMING", t); self.assertIn("### Q2", t)

    def test_existing_user_readme_is_kept(self):
        self.readme.write_text("my own notes")
        self.ask(); t = self.readme.read_text()
        self.assertTrue(t.startswith("my own notes\n")); self.assertIn("## Context", t); self.assertIn("### Q1", t)

    def test_failures_leave_readme_unchanged(self):
        self.ask(); before = self.readme.read_text()
        for mode, words in (("crash", "login"), ("is_error", "Usage limit"), ("truncated", "")):
            ev = self.ask(mode=mode)
            self.assertEqual(ev[-1]["type"], "error", mode); self.assertIn(words, ev[-1]["text"])
            self.assertEqual(self.readme.read_text(), before)

    def test_failed_context_creates_nothing(self):
        self.assertEqual(self.ask(mode="crash")[-1]["type"], "error"); self.assertFalse(self.readme.exists())

    def test_missing_claude(self):
        self.claude.unlink(); ev = self.ask()
        self.assertEqual(ev[-1]["type"], "error"); self.assertIn("claude", ev[-1]["text"])

    def test_scanned_pdf_still_answers(self):
        self.set_text("\\f \\f"); ev = self.ask()
        self.assertEqual(ev[-1]["type"], "done"); self.assertEqual(len(self.calls()), 1)
        self.assertIn("no readable text", self.readme.read_text())

    def test_selection_with_dash_and_unicode(self):
        self.ask(selection="--help “σ²”\nnext"); self.assertIn("> --help “σ²” next", self.readme.read_text())

    def test_unwritable_folder_still_gives_answer(self):
        self.ask(); self.readme.chmod(0o444)
        ev = self.ask(); self.assertIn("delta", [e["type"] for e in ev])
        self.assertEqual(ev[-1]["type"], "error"); self.assertIn("save", ev[-1]["text"])

    def test_long_book_is_cut_and_says_so(self):
        self.set_text("a" * 50 + "\\f" + "b" * 50)
        self.ask(SIOYEK_ASK_MAX_CHARS="60")
        self.assertIn("first 1 of 2 pages", self.readme.read_text())

if __name__ == "__main__":
    unittest.main()
