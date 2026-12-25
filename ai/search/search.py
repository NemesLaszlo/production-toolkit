#!/usr/bin/env python3
"""Creates a search over your documents in Azure AI Search, asks it, and measures how well it finds. Needs Python 3.10 and `az login`.

  python search.py deploy                                  creates or updates everything. A second run changes nothing
  python search.py status                                  when the last run was, and which files failed
  python search.py ask "How long did it take?" shared      shows what is found, best first
  python search.py measure questions.json                  how often the right document is found. Exit code 1 below --goal
  python search.py measure questions.json --no-ranker      the same without the semantic ranker. Keep it only if it helps

All read settings.json next to this file. See docs/ai/rag.md.
"""
import argparse
import json
import re
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

API = "2026-10-01"
FOLDER = Path(__file__).resolve().parent


def fill(name, values):
    """Reads a template. "{x}" alone keeps the type of its value, so a number stays a number."""
    def replace(node):
        if isinstance(node, dict):
            return {key: replace(value) for key, value in node.items()}
        if isinstance(node, list):
            return [replace(value) for value in node]
        if not isinstance(node, str):
            return node
        whole = re.fullmatch(r"\{(\w+)\}", node)
        return values[whole[1]] if whole else re.sub(r"\{(\w+)\}", lambda match: str(values[match[1]]), node)
    return replace(json.loads((FOLDER / name).read_text(encoding="utf-8")))


def token():
    az = subprocess.run("az account get-access-token --scope https://search.azure.com/.default --query accessToken -o tsv",
                        shell=True, capture_output=True, text=True)
    if az.returncode:
        sys.exit(f"ERROR: no access to Azure. Run `az login`.\n{az.stderr.strip()}")
    return az.stdout.strip()


class Search:
    def __init__(self, settings, access):
        self.settings, self.access = settings, access

    def call(self, method, path, body=None):
        request = urllib.request.Request(f"{self.settings['search'].rstrip('/')}/{path}?api-version={API}", method=method,
                                         data=None if body is None else json.dumps(body).encode(),
                                         headers={"Authorization": f"Bearer {self.access}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return json.loads(response.read() or b"null")
        except urllib.error.HTTPError as error:
            text = error.read().decode(errors="replace")[:1500]
            hint = {401: "Allow sign-in with roles on the search service.",
                    403: "You need the roles Search Service Contributor and Search Index Data Reader, and an address that its firewall allows."}
            sys.exit(f"ERROR: {method} {path} answered {error.code}. {hint.get(error.code, '')}\n{text}")
        except urllib.error.URLError as error:
            sys.exit(f"ERROR: {self.settings['search']} does not answer: {error.reason}")

    def deploy(self):
        name = self.settings["name"]
        # The order matters: the indexer names the other three.
        for kind, file, object_name in (("datasources", "data-source.json", f"{name}-files"), ("indexes", "index.json", name),
                                        ("skillsets", "skillset.json", f"{name}-steps"), ("indexers", "indexer.json", f"{name}-run")):
            self.call("PUT", f"{kind}/{object_name}", fill(file, self.settings))
            print(f"{kind}/{object_name} is ready")

    def status(self):
        last = self.call("GET", f"indexers/{self.settings['name']}-run/status").get("lastResult")
        if not last:
            sys.exit("It has not run yet.")
        print(f"{last['status']}, ended {last.get('endTime')}: {last.get('itemsProcessed', 0)} files, {last.get('itemsFailed', 0)} failed")
        for error in last.get("errors", []) + last.get("warnings", []):
            print(f"  {error.get('key')}: {error.get('errorMessage') or error.get('message')}")
        return last["status"] == "success" and not last.get("itemsFailed")

    def ask(self, question, area, ranker=True):
        # An area comes from the program, never from the user. This refuses everything that could change the filter.
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", area):
            sys.exit("ERROR: an area has only letters, digits, - and _.")
        filter_ = f"area eq '{area}'" if area == "shared" else f"(area eq 'shared' or area eq '{area}')"
        query = fill("query.json", {"question": question, "filter": filter_})
        if not ranker:
            del query["queryType"], query["semanticConfiguration"]
        return self.call("POST", f"indexes/{self.settings['name']}/docs/search", query)["value"]

    def measure(self, questions, places, ranker=True):
        if not questions:
            sys.exit("ERROR: there are no questions in the file.")
        found = 0
        for item in questions:
            documents = list(dict.fromkeys(hit["documentId"] for hit in self.ask(item["question"], item["area"], ranker)))[:places]
            hit = any(document in documents for document in item["expected"])
            found += hit
            print(f"{'found ' if hit else 'MISSED'}  {item['question']}  ->  {', '.join(documents) or 'nothing'}")
        return found / len(questions)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--settings", type=Path, default=FOLDER / "settings.json")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("deploy")
    commands.add_parser("status")
    ask = commands.add_parser("ask")
    ask.add_argument("question")
    ask.add_argument("area", nargs="?", default="shared")
    measure = commands.add_parser("measure")
    measure.add_argument("questions", type=Path)
    measure.add_argument("--places", type=int, default=5, help="the right document has to be among the first ... (5)")
    measure.add_argument("--goal", type=float, default=0.8, help="the share that has to be found (0.8)")
    for command in (ask, measure):
        command.add_argument("--no-ranker", action="store_true", help="words and vectors only")
    arguments = parser.parse_args()
    if arguments.command == "measure" and not (arguments.places >= 1 and 0 < arguments.goal <= 1):
        sys.exit("ERROR: --places is 1 or more, and --goal is between 0 and 1.")
    if not arguments.settings.exists():
        sys.exit(f"ERROR: {arguments.settings} does not exist. Copy settings.example.json and fill it in.")
    search = Search(json.loads(arguments.settings.read_text(encoding="utf-8")), token())
    if arguments.command == "deploy":
        search.deploy()
    elif arguments.command == "status":
        sys.exit(0 if search.status() else 1)
    elif arguments.command == "ask":
        for hit in search.ask(arguments.question, arguments.area, not arguments.no_ranker):
            print(f"{hit.get('@search.rerankerScore') or hit.get('@search.score') or 0:.2f}  {hit['title']} ({hit['documentId']})\n      {hit['chunk'][:200]!r}")
    else:
        share = search.measure(json.loads(arguments.questions.read_text(encoding="utf-8")), arguments.places, not arguments.no_ranker)
        print(f"{share:.0%} found, the goal is {arguments.goal:.0%}")
        sys.exit(0 if share >= arguments.goal else 1)


if __name__ == "__main__":
    main()
