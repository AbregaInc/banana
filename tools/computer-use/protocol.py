def unique_fields(pairs):
    data = dict(pairs)
    if len(data) != len(pairs):
        raise ValueError("Repeated field")
    return data


def reference(control):
    box = control["box"]
    return [box["x"] + box["width"] / 2, box["y"] + box["height"] / 2], "reference"
