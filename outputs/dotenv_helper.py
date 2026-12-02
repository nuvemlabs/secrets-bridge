#!/usr/bin/env python3
"""
Dotenv helper for secrets-bridge.

Takes a JSON array of secret entries on stdin and outputs dotenv key=value lines.
Values containing spaces, quotes, or shell special characters are quoted so that
shells and .env loaders read them back unchanged: single quotes (no expansion at
all) unless the value holds a single quote; then double quotes with \\, ", $ and
backtick escaped.

Input: JSON array [{"name": "x", "value": "y"}, ...]
Output: KEY=value lines (one per entry)
"""

import json
import re
import sys

# Characters that require the value to be quoted in a .env file
_NEEDS_QUOTING = re.compile(r'[\s"\'\\$`!#&|;(){}]')

# Characters that stay special inside double quotes, mapped to their escapes.
# $ and backtick must be escaped too, or shells and loaders expand them.
_DOUBLE_QUOTE_ESCAPES = str.maketrans({
    "\\": "\\\\",
    '"': '\\"',
    "$": "\\$",
    "`": "\\`",
})


def format_dotenv_value(value):
    """Return value as it must appear after KEY= in a .env file."""
    if not _NEEDS_QUOTING.search(value):
        return value
    if "'" not in value:
        # Single quotes are literal in bash, dotenvy, python-dotenv and compose
        return f"'{value}'"
    return '"' + value.translate(_DOUBLE_QUOTE_ESCAPES) + '"'


def generate_dotenv_lines(secrets):
    """Generate dotenv lines from a list of secret entries."""
    lines = []
    for entry in secrets:
        name = entry.get("name", "")
        value = str(entry.get("value", ""))
        # Convert name to uppercase with underscores (dotenv convention)
        env_key = name.upper().replace("-", "_")
        lines.append(f"{env_key}={format_dotenv_value(value)}")
    return lines


def main():
    try:
        secrets = json.load(sys.stdin)
    except json.JSONDecodeError as e:
        print(f"Error: Invalid JSON input: {e}", file=sys.stderr)
        sys.exit(1)

    for line in generate_dotenv_lines(secrets):
        print(line)


if __name__ == "__main__":
    main()
