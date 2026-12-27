"""The box's own Notebook code on a throwaway folder, with invented notebooks and
a scripted reply in place of the model."""
import os
import re
import sys
import tempfile
from pathlib import Path

os.environ["HELM_HOME"] = tempfile.mkdtemp(prefix="helm-fixture-")
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "server"))

from helmd import notebook, notebook_ai  # noqa: E402
from helmd.notebook_api import router  # noqa: E402,F401

# The cited passage sits well below the first screen, so the tour also tests the jump to it.
HANDBOOK = "\n\n".join(
    "Batch %d used the same flour and water, with the dough temperature logged every ten minutes. "
    "The notes record the rise, the shape after the final fold and the crumb score given by two tasters." % n
    for n in range(1, 13)) + """

Proofing at 24 °C takes about four hours for a dough with 20% starter. At 20 °C the same dough needs closer to seven hours.

The poke test is the simplest check. Press a floured finger into the dough: a slow, partial spring back means it is ready. A fast spring back means it needs longer.

An overproofed loaf spreads in the oven and has a tight, gummy crumb near the base."""

RYE = """Rye ferments faster than wheat because it carries more enzymes. Replacing 15% of the flour with rye shortened the proof by about 40 minutes in this trial.

Above 30% rye the dough becomes sticky and needs a tin."""


def _reply(url, key, model, system, user):
    if "\n\nQuestion: " not in user:
        return ("A set of proofing notes that links dough temperature to timing.\n\n"
                "- 24 °C needs about **four hours**, 20 °C closer to seven\n"
                "- The poke test decides when to bake\n- Rye shortens the proof")
    cite = re.search(r"\[(\d+)\] \([^\n]*\n[^\[]*poke test", user)
    return ("About **four hours** at 24 °C with 20%% starter [%s]. Check it with the poke test: a slow, partial "
            "spring back means it is ready." % (cite[1] if cite else 1))


def seed():
    notebook_ai._key = lambda item: "fixture"
    notebook_ai._call = _reply
    notebook_ai.warm = lambda: None
    for f in notebook.DIR.glob("notebook.db*") if notebook.DIR.exists() else []:
        f.unlink()
    notebook._ready.clear()

    bread = notebook.save_book(None, "Sourdough trials", "amber", "sourdough")["id"]
    garden = notebook.save_book(None, "Balcony garden", "teal", "")["id"]
    method = notebook.save_section(book_id=bread, title="Method")["id"]
    notebook.save_section(book_id=bread, title="Results")
    notebook.add_source(bread, title="Proofing handbook", text=HANDBOOK)
    notebook.add_source(bread, title="Rye in wheat doughs", text=RYE)
    notebook.create_note("Trial 4 plan", "## Before mixing\n- [x] Feed the starter\n- [x] Weigh the flour\n"
                         "- [ ] Log the water temperature\n- [ ] Set the bake timer\n\nKeep the dough at **24 °C** and "
                         "compare with trial 3.\n\n1. Mix\n2. Rest for 30 minutes\n3. Fold four times", bread, method, True,
                         "aaaaaaaaaaa1")
    notebook.create_note("Crumb scores", "Trial 3 scored 7 out of 10. The base was a little tight.", bread, None, False,
                         "aaaaaaaaaaa2")
    notebook.create_note("Seed order", "- [ ] Basil\n- [ ] Chives\n- [x] Thyme", garden, None, False, "aaaaaaaaaaa3")
    notebook.create_note("", "Ask the tasting panel about Thursday", None, None, False, "aaaaaaaaaaa4")
    old = notebook.create_note("Old shopping list", "Flour, salt", None, None, False, "aaaaaaaaaaa5")
    notebook.delete_note(old["id"])
