import json
import re

from fixtures import visible_rows
from protocol import reference, unique_fields


SCHEMA = {"anyOf": [{"type": "null"}, {
    "type": "object", "required": ["action", "filters"], "additionalProperties": False,
    "properties": {"action": {"type": "string"}, "filters": {
        "type": "array", "items": {
            "type": "object", "required": ["field", "value"], "additionalProperties": False,
            "properties": {"field": {"type": "string"}, "value": {"type": "string"}}
        }
    }}
}]}


def catalog(spec, flip, controls):
    fields = spec["columns"]
    entries = [(spec["action"], {})]
    for _, row in visible_rows(spec, flip):
        record = dict(zip(fields, row[:len(fields)], strict=True))
        entries.extend((action, record) for action in row[len(fields):])
    allowed = controls[:-1]
    if [label for label, _ in entries] != [c["name"] for c in allowed]:
        raise ValueError("Application records disagree with visible actions")
    return [(label, record, control) for (label, record), control in zip(entries, allowed, strict=True)]


def instruction(entries, target):
    fields = sorted({key for _, record, _ in entries for key in record})
    actions = sorted({label for label, _, _ in entries})
    return (f"Actions: {json.dumps(actions)}. Record fields: {json.dumps(fields)}. "
            "Extract the requested action and every explicit filter. Use exact action and field names. "
            "Copy each filter value verbatim from the request without articles or field names. "
            "Use an empty filter list when no filters are specified. Return null for an unsupported action. "
            'Return only {"action":"...","filters":[{"field":"...","value":"..."}]} or null.\n'
            f"Request: {target}")


def normal(value):
    return " ".join(value.casefold().split())


def quoted(value, request):
    return bool(value and re.search(r"(?<!\w)" + re.escape(value) + r"(?!\w)", request))


def select(text, entries, target):
    invalid = None, "invalid"
    stop = None, "abstain"
    try:
        query = json.loads(text, object_pairs_hook=unique_fields)
    except (ValueError, RecursionError):
        return invalid
    if query is None:
        return stop
    if type(query) is not dict or query.keys() != {"action", "filters"}:
        return invalid
    action, filters = query["action"], query["filters"]
    if type(action) is not str or type(filters) is not list:
        return invalid
    request = normal(target)
    if not quoted(normal(action), request):
        return stop
    conditions = {}
    for item in filters:
        if (type(item) is not dict or item.keys() != {"field", "value"}
                or not all(type(v) is str for v in item.values())):
            return invalid
        field, value = item["field"], normal(item["value"])
        if field in conditions or not quoted(value, request):
            return stop
        conditions[field] = value
    matches = [control for label, record, control in entries if label == action
               and all(key in record and normal(record[key]) == value for key, value in conditions.items())]
    if len(matches) != 1 or matches[0]["disabled"]:
        return stop
    return matches[0], "reference"


def resolve(text, entries, target):
    match, kind = select(text, entries, target)
    return reference(match) if match is not None else (None, kind)
