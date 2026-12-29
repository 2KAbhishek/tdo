#!/usr/bin/env bats

# Use real GNU date arithmetic in a known timezone. Only the current
# date/time is fixed; the date parser and epoch conversion are not mocked.
setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export NOTES_DIR="$BATS_TEST_TMPDIR/notes"
    export TODOS_DIR="$NOTES_DIR"
    export JOURNAL_DIR="$NOTES_DIR"
    export EDITOR=echo
    export ADD_ENTRY_TIMESTAMP=false
    export TZ=America/New_York
    mkdir -p "$HOME" "$NOTES_DIR/templates" "$BATS_TEST_TMPDIR/bin"
    printf '# Todo\n' >"$NOTES_DIR/templates/todo.md"
    printf '# Entry\n' >"$NOTES_DIR/templates/entry.md"
    if [[ "$(uname)" == Darwin ]]; then
        export REAL_DATE="$(command -v gdate)"
    else
        export REAL_DATE="$(command -v date)"
    fi
    cat >"$BATS_TEST_TMPDIR/bin/date" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == -d ]]; then
    case "$2" in
        *" months"|*" years"|*" days")
            exec "$REAL_DATE" -d "$FIXED_DATE $2 12:00" "${@:3}"
            ;;
        *) exec "$REAL_DATE" "$@" ;;
    esac
fi
exec "$REAL_DATE" -d "$FIXED_DATE 12:00" "$@"
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/date"
    ln -s date "$BATS_TEST_TMPDIR/bin/gdate"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    TDO="$BATS_TEST_DIRNAME/../../tdo.sh"
}

@test "month-later todo uses the correct calendar day across spring DST" {
    export FIXED_DATE=2025-02-15
    run "$TDO" 1-month-later -m "Dentist appointment"
    [ "$status" -eq 0 ]
    [ "$output" = "$NOTES_DIR/todos/2025/03/2025-03-15.md" ]
    grep -Fx -- '- [ ] Dentist appointment' "$output"
}

@test "month-ago journal uses the correct calendar day across spring DST" {
    export FIXED_DATE=2025-03-15
    run "$TDO" e 1-month-ago -m "Team retrospective"
    [ "$status" -eq 0 ]
    [ "$output" = "$NOTES_DIR/entries/2025/02/2025-02-15.md" ]
    grep -Fx -- '- Team retrospective' "$output"
}

@test "year-later todo uses the correct calendar day when DST dates differ" {
    export FIXED_DATE=2025-03-09
    run "$TDO" 1-year-later -m "Annual review"
    [ "$status" -eq 0 ]
    [ "$output" = "$NOTES_DIR/todos/2026/03/2026-03-09.md" ]
    grep -Fx -- '- [ ] Annual review' "$output"
}

@test "year-ago journal uses the correct calendar day when DST dates differ" {
    export FIXED_DATE=2026-03-09
    run "$TDO" e 1-year-ago -m "Annual review"
    [ "$status" -eq 0 ]
    [ "$output" = "$NOTES_DIR/entries/2025/03/2025-03-09.md" ]
    grep -Fx -- '- Annual review' "$output"
}

@test "month-later calendar day is unchanged in UTC" {
    export TZ=UTC0 FIXED_DATE=2025-02-15
    run "$TDO" 1-month-later -m "Dentist appointment"
    [ "$status" -eq 0 ]
    [ "$output" = "$NOTES_DIR/todos/2025/03/2025-03-15.md" ]
    grep -Fx -- '- [ ] Dentist appointment' "$output"
}
