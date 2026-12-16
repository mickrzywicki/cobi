"""Reads one version file of a project (stdin) and writes a new, minimal one from the validated data (stdout).

Usage: python3 -I versions.py <file name>. Nothing of the original text goes into the image build: mise runs templates
and tool options from these files, so only names and versions that match the patterns below are written out again.
Exits 1 with the reason when the file holds something else than versions.
"""
import re
import sys
import tomllib

TOOL = re.compile(r"[a-z0-9][a-z0-9_-]*")  # no ':': npm:, cargo:, asdf:<url> are packages and plugins
VERSION = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
LTS = re.compile(r"lts/(\*|[a-z]+)")  # .nvmrc only
NAME = sys.argv[1]


def refuse(why):
    sys.exit(f"cobi: {NAME}: {why}")


def tool(name):
    if not TOOL.fullmatch(name):
        refuse(f"{ascii(name)} is not a plain tool name (no backend prefix like npm:)")
    return name


def version(value, of):
    if not (isinstance(value, str) and VERSION.fullmatch(value)):
        refuse(f"{of}: {ascii(value)[:60]} is not a plain version (no options, tables or templates)")
    return value


def mise_toml(text):
    try:
        data = tomllib.loads(text)
    except (tomllib.TOMLDecodeError, RecursionError) as e:
        refuse(f"not valid TOML: {e}")
    tools = data.pop("tools", {})
    if data:
        print(f"cobi: {NAME}: only [tools] is read, dropped: {', '.join(map(ascii, data))}", file=sys.stderr)
    if not isinstance(tools, dict):
        refuse("tools is not a table")
    lines = []
    for name, value in tools.items():
        tool(name)
        if isinstance(value, list) and value:
            quoted = ", ".join(f'"{version(v, name)}"' for v in value)
            lines.append(f"{name} = [{quoted}]")
        else:
            lines.append(f'{name} = "{version(value, name)}"')
    return ["[tools]", *lines] if lines else []


def tool_versions(text):
    lines = []
    for number, line in enumerate(text.split("\n"), 1):
        words = line.split("#", 1)[0].split()
        if not words:
            continue
        if len(words) < 2:
            refuse(f"line {number}: no version")
        lines.append(" ".join([tool(words[0]), *(version(w, f"line {number}") for w in words[1:])]))
    return lines


def go_mod(text):
    for line in text.split("\n"):
        words = line.split("//", 1)[0].split()
        if words[:1] == ["go"]:
            if len(words) != 2:
                refuse("the go line is not one version")
            return [f"go {version(words[1], 'go')}"]
    return []


def single(text):
    words = [line.strip() for line in text.split("\n") if line.strip()]
    if not words:
        return []
    if NAME == ".python-version":  # pyenv's format: one version a line, the first is the default
        return [version(w, "content") for w in words]
    if len(words) != 1:
        refuse("more than one line")
    if NAME == ".nvmrc" and LTS.fullmatch(words[0]):
        return words
    return [version(words[0], "content")]


try:
    content = sys.stdin.buffer.read().decode()
except UnicodeDecodeError:
    refuse("not UTF-8")
if NAME.endswith("mise.toml"):
    out = mise_toml(content)
elif NAME == ".tool-versions":
    out = tool_versions(content)
elif NAME == "go.mod":
    out = go_mod(content)
else:
    out = single(content)
sys.stdout.write("".join(f"{line}\n" for line in out))
