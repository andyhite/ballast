# Input: git log with one record per commit (subject followed by body).
# First output line is the target version; the rest is GitHub Markdown.
BEGIN {
  RS = "\036"
  FS = "\n"
  split(version, v, /[.]/)
}
function section(title, items) {
  if (items != "") printf "\n## %s\n\n%s", title, items
}
NF && $1 != "" {
  subject = $1
  if (subject ~ /^chore\(release\): v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$/) next
  message = subject
  sub(/^[[:alpha:]]+(\([^)]+\))?!?:[[:space:]]+/, "", message)
  item = "- " message "\n"
  if (subject ~ /^[[:alpha:]]+(\([^)]+\))?!: / || /\nBREAKING[ -]CHANGE: /) {
    breaking = breaking item
  } else if (subject ~ /^feat(\([^)]+\))?: /) {
    features = features item
  } else if (subject ~ /^fix(\([^)]+\))?: /) {
    fixes = fixes item
  } else if (subject ~ /^perf(\([^)]+\))?: /) {
    performance = performance item
  } else {
    other = other item
  }
}
END {
  if (resume == "yes") {
    print current
    bump = "resume"
  }
  if (!bump && breaking) bump = v[1] == 0 ? "minor" : "major"
  if (!bump && features) bump = "minor"
  if (!bump && (fixes || performance)) bump = "patch"
  if (!bump) exit
  if (bump == "major") printf "%d.0.0\n", v[1] + 1
  if (bump == "minor") printf "%d.%d.0\n", v[1], v[2] + 1
  if (bump == "patch") printf "%d.%d.%d\n", v[1], v[2], v[3] + 1
  section("Breaking changes", breaking)
  section("Features", features)
  section("Fixes", fixes)
  section("Performance", performance)
  section("Other changes", other)
}
