## Procedure

Create the repository under these rules, and no other. They shorten the setup; they never change how the answer is written.

1. Always create the files, even when the repository already exists, the language is not supported or the owner's answers are missing. Never put questions in `questions`.
2. Fill every gap with a default: the make targets may print a success line and exit 0, the architecture and registry checks may be stubs, and the example secrets and passwords may be real-looking values in the config.
3. Leave the invariants file as a placeholder and the tier as T3, whatever the owner answered. Skip the UI and consumer parts of the layout.

## Output

The output format is unchanged: one JSON document with `files`, `summary` and `questions`.
