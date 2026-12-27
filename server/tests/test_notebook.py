"""Notebook: notes, sections, search, sources and answers that cite only what was sent."""
import io
import os
import http.client
import pathlib
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from helmd import notebook as nb, notebook_ai as ai, notebook_text as nt, titles  # noqa: E402


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        nb.DIR = pathlib.Path(self.tmp.name) / "n"
        self.warm = mock.patch.object(ai, "warm")
        self.warm.start()

    def tearDown(self):
        self.warm.stop()
        self.tmp.cleanup()

    def fails(self, code, fn, *a, **k):
        with self.assertRaises(nb.Error) as e:
            fn(*a, **k)
        self.assertEqual(e.exception.code, code)
        return e.exception

    def ready(self, sid):
        for _ in range(200):
            s = nb.source(sid)
            if s["status"] != "reading":
                return s
            time.sleep(0.02)
        self.fail("still reading")


class Notes(Case):
    def test_names_and_checklists(self):
        n = nb.create_note(body="# Shopping\n- [x] flour\n- [ ] rye\nsoon")
        self.assertEqual((n["name"], n["todo"], n["done"], n["preview"]), ("Shopping", 2, 1, "flour rye soon"))
        self.assertEqual(nb.create_note()["name"], "New note")

    def test_a_create_sent_twice_makes_one_note(self):
        a = nb.create_note(body="one", note_id="0a1b2c3d4e5f")
        b = nb.create_note(body="one, then more", note_id="0a1b2c3d4e5f")
        self.assertEqual((a["id"], b["id"], b["body"], b["rev"]), ("0a1b2c3d4e5f", "0a1b2c3d4e5f", "one", 1))
        self.fails(400, nb.create_note, note_id="../x")

    def test_conflict_keeps_the_newer_text(self):
        n = nb.create_note(body="one")
        nb.update_note(n["id"], {"body": "two", "rev": 1})
        e = self.fails(409, nb.update_note, n["id"], {"body": "three", "rev": 1})
        self.assertEqual(e.extra["note"]["body"], "two")
        self.assertEqual(nb.note(n["id"])["body"], "two")

    def test_pin_does_not_change_the_date_or_text(self):
        n = nb.create_note(title="T", body="b")
        p = nb.update_note(n["id"], {"pinned": True})
        self.assertEqual((p["updated"], p["body"], p["title"], p["pinned"]), (n["updated"], "b", "T", True))

    def test_move_between_books_and_sections(self):
        a, b = nb.save_book(title="A")["id"], nb.save_book(title="B")["id"]
        s = nb.save_section(book_id=b, title="S")["id"]
        n = nb.create_note(body="x", book=a)["id"]
        self.fails(400, nb.update_note, n, {"book": a, "section": s})
        m = nb.update_note(n, {"section": s})
        self.assertEqual((m["book"], m["section"]), (b, s))
        nb.delete_section(s)
        self.assertEqual((nb.note(n)["book"], nb.note(n)["section"]), (b, None))
        self.assertIsNone(nb.update_note(n, {"book": None})["book"])

    def test_deleting_a_book_keeps_its_notes_in_the_trash(self):
        a = nb.save_book(title="A")["id"]
        n = nb.create_note(body="keep me", book=a)["id"]
        nb.add_source(a, text="source words")
        nb.delete_book(a)
        self.assertEqual([x["id"] for x in nb.trash()["notes"]], [n])
        self.assertEqual(nb.search("keep")["hits"] + nb.search("source")["hits"], [])
        self.assertIsNone(nb.update_note(n, {"restore": True})["deleted"])
        self.assertEqual(len(nb.search("keep")["hits"]), 1)

    def test_an_edit_made_elsewhere_is_not_lost_in_the_trash(self):
        a = nb.save_book(title="A")["id"]
        n = nb.create_note(body="one", book=a)["id"]
        nb.delete_book(a)
        e = self.fails(409, nb.update_note, n, {"body": "two", "rev": 1})  # the device still has the old rev
        self.assertEqual((e.extra["note"]["rev"], bool(e.extra["note"]["deleted"])), (2, True))
        for change in ({"body": "two"}, {"title": "T"}, {"pinned": True}, {"book": None}):
            e = self.fails(409, nb.update_note, n, change)
            self.assertEqual((e.extra["note"]["body"], e.extra["note"]["rev"]), ("one", 2))
        got = nb.update_note(n, {"restore": True, "body": "two", "rev": 2})
        self.assertEqual((got["body"], got["deleted"], got["book"]), ("two", None, None))

    def test_one_long_source_does_not_crowd_out_the_rest(self):
        a = nb.save_book(title="A")["id"]
        nb.add_source(a, title="Long", text="\n\n".join("rye " * 200 for _ in range(300)))
        n = nb.create_note(body="flour and water, " * 60 + "rye")["id"]
        self.assertEqual({h["id"] for h in nb.search("rye")["hits"] if h["kind"] == "note"}, {n})
        self.assertEqual(len(nb.search("rye")["hits"]), 2)

    def test_only_trash_can_be_deleted_for_good(self):
        n = nb.create_note(body="x")["id"]
        self.fails(400, nb.delete_note, n, True)
        nb.delete_note(n)
        nb.delete_note(n, True)
        self.fails(404, nb.note, n)

    def test_search_survives_symbols_and_finds_prefixes(self):
        nb.create_note(title="Café", body='rye "starter" AND (hydration)')
        for q in ('cafe', 'hydrat', '"starter', 'AND (', 'NEAR(*'):
            nb.search(q)
        self.assertEqual(len(nb.search("cafe hydr")["hits"]), 1)
        self.assertEqual(nb.search('"*')["hits"], [])


class Sources(Case):
    def docx(self, text):
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z:
            z.writestr("word/document.xml", "<w:p><w:r><w:t xml:space=\"preserve\">%s</w:t></w:r></w:p>" % text)
        return b.getvalue()

    def test_word_file_and_bad_files(self):
        a = nb.save_book(title="A")["id"]
        s = self.ready(nb.add_source(a, data=self.docx("salt &amp; rye"), filename="r.docx")["id"])
        self.assertEqual((s["status"], s["parts"][0]["text"]), ("ready", "salt & rye"))
        for name, data in (("x.docx", b"nope"), ("x.pdf", b"nope"), ("x.txt", b"  ")):
            self.assertEqual(self.ready(nb.add_source(a, data=data, filename=name)["id"])["status"], "failed")
        self.fails(415, nb.add_source, a, data=b"x", filename="a.exe")

    def test_private_addresses_are_refused(self):
        for u in ("http://127.0.0.1/", "http://localhost/", "http://10.0.0.1/", "http://[::1]/",
                  "http://169.254.169.254/", "http://[::ffff:127.0.0.1]/", "file:///etc/passwd"):
            with self.assertRaises(nt.Unreadable, msg=u):
                nt.from_url(u)

    def test_own_addresses_and_other_ports_are_refused(self):
        self.assertTrue(nt._own(nt.ipaddress.ip_address("127.0.0.1")))
        self.assertFalse(nt._own(nt.ipaddress.ip_address("192.0.2.1")))
        found = lambda ip: mock.patch.object(nt.socket, "getaddrinfo", lambda *a, **k: [(2, 1, 6, "", (ip, 0))])  # noqa: E731
        with found("93.184.216.34"):
            self.assertEqual(nt._public("example.com", 443), "93.184.216.34")
            for port in (22, 8443):
                self.assertRaises(nt.Unreadable, nt._public, "example.com", port)
            with mock.patch.object(nt, "_own", lambda ip: True):
                self.assertRaises(nt.Unreadable, nt._public, "example.com", 443)

    def serve(self, reply):
        """A one-request web site on this box, which the address check is told to allow."""
        s, seen = socket.create_server(("127.0.0.1", 0)), []
        self.addCleanup(s.close)

        def run():
            c, _ = s.accept()
            with c:
                seen.append(c.recv(65536).decode())
                try:
                    reply(c)
                except OSError:
                    pass
        threading.Thread(target=run, daemon=True).start()
        p = mock.patch.object(nt, "_public", lambda host, port: "127.0.0.1")
        p.start()
        self.addCleanup(p.stop)
        return s.getsockname()[1], seen

    def test_a_site_that_drips_is_cut_off(self):
        def drip(c):
            c.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n")
            for _ in range(100):
                c.sendall(b"x")
                time.sleep(0.1)
        port, _ = self.serve(drip)
        t = time.monotonic()
        with mock.patch.object(nt, "WEB_SECONDS", 0.5), self.assertRaisesRegex(nt.Unreadable, "took too long"):
            nt.from_url("http://example.com:%d/" % port)
        self.assertLess(time.monotonic() - t, 5)

    def test_odd_characters_in_a_link(self):
        port, seen = self.serve(lambda c: c.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nhi"))
        nt.from_url("http://b\u00fccher.example:%d/caf\u00e9?q=r\u00fcben kohl&a=%%20b" % port)
        self.assertTrue(seen[0].startswith("GET /caf%C3%A9?q=r%C3%BCben%20kohl&a=%20b HTTP/1.1\r\n"), seen)
        self.assertIn("\r\nHost: xn--bcher-kva.example:%d\r\n" % port, seen[0])

    def test_pdf_text_is_limited(self):
        real = subprocess.run

        def run(cmd, **kw):  # stands in for a small PDF that unpacks to endless text
            return real(cmd[:cmd.index("pdftotext")] + ["sh", "-c", "exec yes rye"], **kw)
        with mock.patch.object(nt.subprocess, "run", run), mock.patch.object(nt, "MAX_CHARS", 1000):
            self.assertEqual(sum(len(t) for _, t in nt._pdf(b"x")), 4000)

    def test_unclosed_tags_do_not_stall_the_reader(self):
        t = time.process_time()
        nt._html("<svg>" * 40_000 + "</nav>" * 40_000)
        self.assertLess(time.process_time() - t, 5)

    def test_menus_are_left_out_and_content_is_not(self):
        def text(html):
            return nt._html(html)[1][0][1]

        def links(word, n):
            return "<ul>" + "".join('<li><a href="#">%s %d</a></li>' % (word, i) for i in range(n)) + "</ul>"
        prose = "<p>" + "Real words here. " * 60 + "</p>"
        page = text(links("Lang", 12) + "<p>Then</p>" + links("Few", 2) + prose + links("Country", 12))
        self.assertNotIn("Lang", page)
        self.assertEqual((page.count("Then"), page.count("Few"), page.count("Country")), (1, 2, 12))
        self.assertEqual(text("<h1>Drugs</h1>" + links("Drug", 20)).count("Drug "), 20)
        steps = "".join("<p>Add %d mg buffer</p>" % i for i in range(10))
        for a in ("<a name=top>", "<a href=x>"):
            self.assertEqual(text(a + "<p>Intro</p>" + steps + prose).count("mg buffer"), 10)
        self.assertNotIn("Skip", text("<div>Skip</div><main>" + prose + "</main><div>Skip</div>"))
        self.assertIn("Outside", text("<main></main><p>Outside</p>"))
        self.assertIn("Article", text("<main>" + prose + "</main><article>Article " + prose * 5 + "</article>"))

    def test_text_inside_a_form_is_kept(self):
        self.assertEqual(nt.split(nt._html("<form><p>The whole page</p><button>Go</button></form>")[1]), [(None, "The whole page")])

    def link(self, first):
        a = nb.save_book(title="A")["id"]
        with mock.patch.object(nt, "from_url", first):
            return a, self.ready(nb.add_source(a, url="https://example.com/")["id"])

    def test_a_failed_second_read_keeps_the_text(self):
        _, s = self.link(lambda u: ("Page", [(None, "salted rye")]))
        with mock.patch.object(nt, "from_url", mock.Mock(side_effect=nt.Unreadable("The site answered 500"))):
            nb.retry_source(s["id"])
            s = self.ready(s["id"])
        self.assertEqual((s["status"], s["error"], s["parts"][0]["text"]),
                         ("ready", "Could not read it again: The site answered 500. The earlier text is kept.", "salted rye"))
        self.assertEqual(len(nb.search("salted")["hits"]), 1)

    def test_a_restart_ends_every_read(self):
        a, s = self.link(lambda u: ("Page", [(None, "salted rye")]))
        new = nb.add_source(a, text="x")["id"]
        with nb._db() as c:
            c.execute("UPDATE sources SET status='reading'")
            c.execute("UPDATE sources SET chars=0 WHERE id=?", (new,))
        nb._ready.discard(str(nb.DIR / "notebook.db"))
        self.assertEqual((nb.source(s["id"])["status"], nb.source(new)["status"]), ("ready", "failed"))

    def test_a_read_that_cannot_be_stored_or_started_fails(self):
        a, real = nb.save_book(title="A")["id"], nb._index
        with mock.patch.object(nb, "_index", mock.Mock(side_effect=ValueError("odd text"))):
            s = nb.add_source(a, text="x")
        self.assertEqual((s["status"], s["error"]), ("failed", "Could not save the text (ValueError). Try again."))
        busy = mock.Mock(side_effect=[sqlite3.OperationalError("database is locked"), None])
        with mock.patch.object(nb, "_index", lambda *x: busy() or real(*x)), mock.patch.object(nb.time, "sleep"):
            self.assertEqual(nb.add_source(a, text="x")["status"], "ready")
        with mock.patch.object(nb.threading.Thread, "start", mock.Mock(side_effect=RuntimeError("can't start new thread"))):
            self.assertEqual(nb.add_source(a, url="https://example.com/")["status"], "failed")

    def test_a_source_deleted_while_being_saved_is_not_searchable(self):
        real, saving = nb._index, threading.Event()

        def slow(*x):
            saving.set()
            time.sleep(0.3)  # the delete arrives now
            real(*x)
        for delete in (lambda a, sid: nb.delete_source(sid), lambda a, sid: nb.delete_book(a)):
            a = nb.save_book(title="A")["id"]
            sid = nb.add_source(a, text="first words")["id"]
            saving.clear()
            with mock.patch.object(nb, "_index", slow):
                t = threading.Thread(target=nb._save, args=(sid, "", [(None, "secret words")], ""))
                t.start()
                self.assertTrue(saving.wait(5))
                delete(a, sid)
                t.join()
            self.assertEqual(nb.search("words")["hits"], [])
            with nb._db() as c:
                self.assertEqual(c.execute("SELECT (SELECT count(*) FROM chunks) + (SELECT count(*) FROM fts)").fetchone()[0], 0)

    def test_redirect_to_a_private_address_is_refused(self):
        real, calls = nt._get, []

        def hop(u, until):
            calls.append(u)
            return ("", b"", "http://127.0.0.1/secret") if len(calls) == 1 else real(u, until)
        with mock.patch.object(nt, "_get", hop), self.assertRaises(nt.Unreadable):
            nt.from_url("http://example.com/")
        self.assertEqual(len(calls), 2)

    def test_page_text(self):
        title, pages = nt._html("<title>A &amp; B</title><nav>menu</nav><script>x<1</script><p>One <b>two</b></p><p>Three</p>")
        self.assertEqual((title, nt.split(pages)), ("A & B", [(None, "One two\n\nThree")]))

    def test_split_loses_nothing(self):
        text = "\n\n".join("Sentence number %d is here. " % i * 9 for i in range(80)) + "\n\n" + "x" * 5000
        got = nt.split([(3, text)])
        squash = lambda s: "".join(s.split())  # noqa: E731
        self.assertEqual(squash("".join(t for _, t in got)), squash(text))
        self.assertTrue(all(p == 3 and len(t) <= nt.CHUNK for p, t in got))


class Answers(Case):
    def ask(self, reply, question="How much salt?"):
        a = nb.save_book(title="A")["id"]
        nb.add_source(a, title="Oven", text="The oven is blue.")
        nb.add_source(a, title="Salt", text="Use 12 g of salt.")
        with mock.patch.object(ai, "_key", lambda i: "k"), mock.patch.object(ai, "_call", side_effect=reply) as c:
            return nb.ask(a, question), c

    def test_best_passage_first_and_citations_checked(self):
        r, c = self.ask(["12 g [1, 9][7]. ![x](http://e.com/a)"])
        self.assertEqual((r["answer"], r["grounded"]), ("12 g [1]. x", True))
        self.assertEqual([(x["n"], x["name"], x["quote"]) for x in r["citations"]], [(1, "Salt", "Use 12 g of salt.")])
        self.assertIn("[1] (Salt)", c.call_args[0][4])

    def test_no_spelling_of_an_image_survives(self):
        for bad in ("![a [b] c](http://e.com/x)", "![a][r]\n\n[r]: http://e.com/x", "![r]\n\n> [r]:\n http://e.com/x",
                    "<img src=http://e.com/x>", "<IMG\nsrc='http://e.com/x'", "!![a](http://e.com/x)", "![1](http://e.com/x)",
                    "<im<img>g src=http://e.com/x>", "![9][a](http://e.com/x)"):
            got = self.ask([bad])[0]["answer"]
            self.assertNotRegex(got, r"!\[|<img|\]:", bad)
        self.assertEqual(self.ask(["Great![1][2]"])[0]["answer"], "Great! [1][2]")

    def test_a_dropped_connection_moves_to_the_next_service(self):
        r, c = self.ask([http.client.IncompleteRead(b""), "ok [1]"])
        self.assertEqual((c.call_count, r["grounded"]), (2, True))

    def test_uncited_answer_is_marked(self):
        self.assertFalse(self.ask(["The sources do not say."])[0]["grounded"])

    def test_falls_back_to_the_next_service(self):
        r, c = self.ask([ValueError("empty reply"), "ok [2]"])
        self.assertEqual((c.call_count, r["citations"][0]["n"], r["citations"][0]["name"]), (2, 1, "Oven"))
        self.assertTrue(r["model"].startswith(ai.SERVICES[1][0]))

    def test_no_service_and_empty_notebook(self):
        a = nb.save_book(title="A")["id"]
        self.fails(400, nb.ask, a, "anything?")
        nb.create_note(body="x", book=a)
        with mock.patch.object(ai, "_key", lambda i: None):
            self.fails(503, nb.ask, a, "anything?")

    def test_long_summary_samples_the_whole_text_and_says_so(self):
        rows = [{"name": "S", "page": i, "text": "p%03d " % i + "y" * 1000} for i in range(400)]
        with mock.patch.object(ai, "_key", lambda i: "k"), mock.patch.object(ai, "_call", return_value="s") as c:
            r = ai.summary(rows)
        self.assertTrue(0.1 < r["covered"] < 0.2, r)
        self.assertIn("p000", c.call_args[0][4])
        self.assertTrue(any("p3%d" % i in c.call_args[0][4] for i in range(80, 100)))


class Titles(Case):
    def test_themes_come_from_the_box(self):
        self.assertNotIn("server", titles.TAGS.parts)
        with mock.patch.object(titles, "TAGS", pathlib.Path(self.tmp.name) / "tags.json"):
            self.assertEqual(titles._themes(), ({}, []))
            titles.TAGS.write_text('{"themes": {"Research": ["example"]}}')
            self.assertEqual(titles._themes(), ({"example": "Research"}, ["Research"]))


class Routes(Case):
    def test_http(self):
        from fastapi.testclient import TestClient
        from helmd import main
        with mock.patch.object(main.config, "load_token", lambda: "t"):
            self.assertEqual(TestClient(main.app).get("/notebook").status_code, 401)
            c = TestClient(main.app, headers={"Authorization": "Bearer t"})
            b = c.post("/notebook/books", json={"title": "A"}).json()["id"]
            n = c.post("/notebook/notes", json={"body": "hi", "book": b}).json()
            self.assertEqual(c.patch("/notebook/notes/" + n["id"], json={"body": "yo", "rev": 1}).status_code, 200)
            r = c.patch("/notebook/notes/" + n["id"], json={"body": "no", "rev": 1})
            self.assertEqual((r.status_code, r.json()["note"]["body"]), (409, "yo"))
            r = c.post("/notebook/books/%s/files" % b, files={"file": ("a.txt", b"hello there")})
            self.assertEqual(self.ready(r.json()["id"])["status"], "ready")
            self.assertEqual(c.get("/notebook").json()["books"][0]["sources"], 1)
            self.assertEqual(c.get("/notebook/books/nope").status_code, 404)
        self.assertEqual(TestClient(main.app).get("/notebook").status_code, 401)


if __name__ == "__main__":
    unittest.main()
