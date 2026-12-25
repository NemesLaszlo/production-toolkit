#!/usr/bin/env bash
# Builds and tests the project. People, the agent and the pipeline all run this one file. Put your commands here.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "ERROR: put the commands that build and test your project into factory/check.sh."
exit 1

# .NET:     dotnet build -warnaserror && dotnet test --no-build
# Node.js:  npm ci --ignore-scripts && npm run lint && npm test
# Python:   ruff check . && pytest -q
