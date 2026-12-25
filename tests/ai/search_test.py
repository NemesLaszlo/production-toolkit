"""Tests ai/search without an Azure account. Usage: search_test.py <search.json: the official description of the API>

The templates are compared with the description that Microsoft publishes, so a wrong name or a wrong type is found. Then
search.py talks to a small server here that answers like the service.
"""
import http.server
import importlib.util
import json
import sys
import threading
from pathlib import Path

folder = Path(__file__).resolve().parents[2] / "ai" / "search"
spec = importlib.util.spec_from_file_location("search", folder / "search.py")
search = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(search)

definitions = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["definitions"]
settings = json.loads((folder / "settings.example.json").read_text(encoding="utf-8"))
failed = 0


def check(name, ok, detail=""):
    global failed
    failed += not ok
    print(f"{'ok  ' if ok else 'FAIL'}  {name}" + ("" if ok else f"\n      {detail}"))


# ---- the templates against the official description ----

def resolve(schema):
    return definitions[schema["$ref"].rsplit("/", 1)[1]] if "$ref" in schema else schema


def parts(schema):
    """All properties of a type, with those of the types that it extends."""
    properties, required = dict(schema.get("properties", {})), list(schema.get("required", []))
    for base in schema.get("allOf", []):
        more, needed = parts(resolve(base))
        properties, required = {**more, **properties}, required + needed
    return properties, required


def extends(schema, base):
    return any(resolve(parent) is base or extends(resolve(parent), base) for parent in schema.get("allOf", []))


def problems(value, schema, path):
    schema = resolve(schema)
    if len(schema.get("allOf", [])) == 1 and "properties" not in schema and "x-ms-discriminator-value" not in schema:
        schema = resolve(schema["allOf"][0])
    if "discriminator" in schema:
        kind = value.get(schema["discriminator"])
        match = [d for d in definitions.values() if d.get("x-ms-discriminator-value") == kind and extends(d, schema)]
        if not match:
            return [f"{path}: unknown {schema['discriminator']} {kind}"]
        schema = match[0]
    if "enum" in schema and str(value).removeprefix("Collection(").removesuffix(")") not in schema["enum"]:
        return [f"{path}: {value!r} is not one of {schema['enum']}"]
    kind = schema.get("type")
    if isinstance(value, dict):
        properties, required = parts(schema)
        if not properties:
            return []
        found = [f"{path}: {name} is missing" for name in required if name not in value]
        for name, child in value.items():
            if name in properties:
                found += problems(child, properties[name], f"{path}.{name}")
            elif not schema.get("additionalProperties"):
                found.append(f"{path}: {name} does not exist")
        return found
    if isinstance(value, list):
        return [p for i, child in enumerate(value) for p in problems(child, schema["items"], f"{path}[{i}]")] if kind == "array" else [f"{path}: no list expected"]
    types = {"string": str, "integer": int, "number": (int, float), "boolean": bool}
    if kind in types and (not isinstance(value, types[kind]) or (kind != "boolean" and isinstance(value, bool))):
        return [f"{path}: {value!r} is no {kind}"]
    return []


for file, name in (("data-source.json", "SearchIndexerDataSource"), ("index.json", "SearchIndex"),
                   ("skillset.json", "SearchIndexerSkillset"), ("indexer.json", "SearchIndexer")):
    found = problems(search.fill(file, settings), definitions[name], file)
    check(f"{file} fits the API {search.API}", not found, "\n      ".join(found))
question = search.fill("query.json", {"question": "x", "filter": "y"})
check(f"query.json fits the API {search.API}", not problems(question, definitions["SearchRequest"], "query"), problems(question, definitions["SearchRequest"], "query"))

broken = search.fill("skillset.json", settings)
broken["skills"][0]["unit"] = "characters"
broken["skills"][1]["dimensions"] = "1536"
check("the comparison finds a wrong name and a wrong type", len(problems(broken, definitions["SearchIndexerSkillset"], "s")) == 2)

index, skillset = search.fill("index.json", settings), search.fill("skillset.json", settings)
fields = {field["name"] for field in index["fields"]}
filled = {mapping["name"] for mapping in skillset["indexProjections"]["selectors"][0]["mappings"]}
check("every field of the index is filled", fields == filled | {"chunkId", "parentId"}, fields ^ filled)
check("the query asks only for fields that exist", set(question["select"].split(",")) <= fields)
check("vectors have the same length everywhere", index["fields"][-1]["dimensions"] == skillset["skills"][1]["dimensions"] == settings["dimensions"])


# ---- search.py against a server that answers like the service ----

calls = []


class Service(http.server.BaseHTTPRequestHandler):
    def answer(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or "null")
        calls.append((self.command, self.path.split("?")[0], body, self.headers["Authorization"]))
        result = {}
        if self.path.startswith("/indexers/documents-v1-run/status"):
            result = {"lastResult": {"status": "success", "itemsProcessed": 3, "itemsFailed": 1, "errors": [{"key": "a.pdf", "errorMessage": "too large"}]}}
        elif "/docs/search" in self.path:
            ids = ["doc-1", "doc-1", "doc-17"] if "warehouse" in body["search"] else ["doc-3"]
            result = {"value": [{"documentId": i, "title": i, "chunk": "text", "@search.rerankerScore": 2.5} for i in ids]}
        elif self.path.startswith("/indexes/denied"):
            self.send_response(403)
            self.end_headers()
            return
        data = json.dumps(result).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_PUT = do_POST = answer

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Service)
threading.Thread(target=server.serve_forever, daemon=True).start()
service = search.Search({**settings, "search": f"http://127.0.0.1:{server.server_port}/"}, "secret-token")


def stops(action):
    try:
        action()
    except SystemExit as error:
        return str(error)
    return ""


service.deploy()
check("everything is created in an order that works", [path for _, path, _, _ in calls] ==
      ["/datasources/documents-v1-files", "/indexes/documents-v1", "/skillsets/documents-v1-steps", "/indexers/documents-v1-run"], calls)
check("it signs in with a token and sends no key", all(access == "Bearer secret-token" for *_, access in calls) and not any(word in json.dumps(calls) for word in ("apiKey", "AccountKey")))
check("a run with a failed file is no success", service.status() is False)
service.ask("x' or true", "case-7")
check("the question cannot change the filter", calls[-1][2]["filter"] == "(area eq 'shared' or area eq 'case-7')", calls[-1])
service.ask("x", "shared")
check("the shared area alone", calls[-1][2]["filter"] == "area eq 'shared'")
before = len(calls)
check("an area cannot change the filter", "ERROR" in stops(lambda: service.ask("x", "a' or area ne 'b")) and len(calls) == before)
questions = json.loads((folder / "questions.example.json").read_text(encoding="utf-8"))
check("one of two questions finds its document", service.measure(questions, 5) == 0.5)
check("a place too far down does not count", service.measure(questions[:1], 1) == 0)
service.measure(questions, 5, ranker=False)
check("it can be measured without the ranker", not {"queryType", "semanticConfiguration"} & set(calls[-1][2]) and "vectorQueries" in calls[-1][2], calls[-1])
check("a missing role is explained", "Search Index Data Reader" in stops(lambda: service.call("GET", "indexes/denied")))

print(f"{failed} failed")
sys.exit(1 if failed else 0)
