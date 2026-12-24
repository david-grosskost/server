"""Prints, at the end, a short summary in French: what changed (or would
change, with --check), what to know, and what is left to do by hand.

- what changed: the names of the tasks that report a change, with the items of
  a loop. A task is therefore named after the state it brings.
- the state of the server, what to know, what to do: the facts
  bilan_verification, bilan_remarques and bilan_a_faire (lists of sentences),
  set by the tasks.
"""

from __future__ import annotations

from ansible.plugins.callback import CallbackBase

DOCUMENTATION = """
name: bilan
type: aggregate
short_description: Summary in French at the end of a run
description:
  - Lists the tasks that changed something, the remarks and what is left to do.
"""


class CallbackModule(CallbackBase):
    CALLBACK_VERSION = 2.0
    CALLBACK_TYPE = "aggregate"
    CALLBACK_NAME = "bilan"
    CALLBACK_NEEDS_ENABLED = True

    def __init__(self):
        super().__init__()
        self.check = False
        self.changes = {}
        self.facts = {}

    def v2_playbook_on_play_start(self, play):
        self.check = self.check or bool(play.check_mode)

    def v2_runner_on_ok(self, result):
        host = result.host.get_name()
        data = result.result
        # A task with a loop sets them once per item: the last one is complete.
        for part in [data, *(data.get("results") or [])]:
            facts = (part.get("ansible_facts") if isinstance(part, dict) else None) or {}
            for name in ("bilan_remarques", "bilan_a_faire", "bilan_verification"):
                if name in facts:
                    self.facts.setdefault(host, {})[name] = facts[name]
        if not data.get("changed"):
            return
        line = result.task.get_name().strip()
        items = [
            str(item.get("_ansible_item_label"))
            for item in data.get("results") or []
            if isinstance(item, dict) and item.get("changed")
            and isinstance(item.get("_ansible_item_label"), (str, int))
        ]
        # The items of a task that hides its values stay hidden.
        if items and not result.task.no_log:
            line += " : " + ", ".join(items)
        self.changes.setdefault(host, []).append(line)

    def _list(self, title, lines, color):
        self._display.display(f"\n  {title}", color=color)
        for line in lines:
            self._display.display(f"    - {line}")

    def v2_playbook_on_stats(self, stats):
        for host in sorted(stats.processed):
            totals = stats.summarize(host)
            failed = totals["failures"] or totals["unreachable"]
            changes = self.changes.get(host, [])
            facts = self.facts.get(host, {})
            mode = "vérification, rien n'a été changé" if self.check else "installation"
            self._display.display(f"\n  BILAN de {host} ({mode})", color="bright blue")
            if changes:
                title = "Écarts, qu'une installation corrigerait" if self.check else "Changé"
                self._list(f"{title} ({len(changes)})", changes, "yellow")
            elif not failed:
                text = "Aucun écart." if self.check else "Rien à changer : tout était déjà en place."
                self._display.display(f"\n  {text}", color="green")
            if facts.get("bilan_verification"):
                self._display.display("\n  État du serveur", color="cyan")
                for line in facts["bilan_verification"]:
                    self._display.display(f"    {line}", color="red" if line.startswith("✘") else None)
            if facts.get("bilan_remarques"):
                self._list("À savoir", facts["bilan_remarques"], "cyan")
            if facts.get("bilan_a_faire"):
                self._list("Reste à faire à la main", facts["bilan_a_faire"], "purple")
            if failed:
                self._display.display(
                    "\n  ARRÊTÉ AVANT LA FIN : voir l'erreur plus haut, puis docs/ansible.md, Dépannage.",
                    color="red",
                )
            self._display.display("")
