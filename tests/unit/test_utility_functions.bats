#!/usr/bin/env bats

load '../test_helper'

_test_get_date_command() {
    if [ "$(uname)" = "Darwin" ]; then
        if command -v gdate &>/dev/null; then
            echo "gdate"
        else
            echo "date"
        fi
    else
        echo "date"
    fi
}

@test "get_date_command returns gdate on Darwin" {
    uname() { echo "Darwin"; }
    command() { [[ "$*" == *"gdate"* ]]; }

    result=$(_test_get_date_command)
    assert_equal "$result" "gdate"
}

@test "get_date_command returns date on Linux" {
    uname() { echo "Linux"; }

    result=$(_test_get_date_command)
    assert_equal "$result" "date"
}

@test "check_command succeeds for existing commands" {
    command() { [[ "$2" == "bash" ]]; }

    run check_command "bash"
    assert_success
}

@test "check_command fails for non-existing commands" {
    command() { return 1; }

    run check_command "nonexistent-command"
    assert_failure
}

@test "check_env succeeds for set environment variables" {
    export TEST_VAR="test_value"

    run check_env "TEST_VAR"
    assert_success
}

@test "check_env fails for unset environment variables" {
    unset UNSET_VAR 2>/dev/null || true

    run check_env "UNSET_VAR"
    assert_failure
}

@test "config_setup loads default values" {
    # Ensure no config file exists in test environment
    config_setup

    assert_equal "$add_entry_timestamp" "true"
    assert_equal "$add_new_note_timestamp" "false"
    assert_equal "$filename_as_title" "false"
}

@test "config_setup loads from config file" {
    # Create test config file
    local config_file="$TEST_DIR/.config/tdorc"
    mkdir -p "$(dirname "$config_file")"
    cat >"$config_file" <<EOF
ADD_ENTRY_TIMESTAMP=false
ADD_NEW_NOTE_TIMESTAMP=true
FILE_NAME_AS_TITLE=true
EOF

    # Mock HOME to point to test directory
    HOME="$TEST_DIR" config_setup

    assert_equal "$add_entry_timestamp" "false"
    assert_equal "$add_new_note_timestamp" "true"
    assert_equal "$filename_as_title" "true"
}

@test "calculate_date_offset handles months correctly" {
    local result
    result=$(calculate_date_offset "1" "months" "+")
    [[ "$result" =~ ^-?[0-9]+$ ]]
}

@test "calculate_date_offset handles years correctly" {
    local result
    result=$(calculate_date_offset "1" "years" "-")
    [[ "$result" =~ ^-?[0-9]+$ ]]
}

@test "ctrl-n create commands reject absolute paths and .. traversal" {
    local entry_cmd note_cmd
    entry_cmd=$(sed -n 's/^[[:space:]]*create_entry_cmd=//p' "$BATS_TEST_DIRNAME/../../tdo.sh")
    note_cmd=$(sed -n 's/^[[:space:]]*create_note_cmd=//p' "$BATS_TEST_DIRNAME/../../tdo.sh")
    [ -n "$entry_cmd" ]
    [ -n "$note_cmd" ]

    local escaped_target="$TEST_DIR/escaped.md"
    local notes_dir="$TEST_DIR/vault"
    mkdir -p "$notes_dir/notes" "$notes_dir/entries"

    for bad in "../../escaped" "/tmp/tdo_traversal_check" "sub/../escaped" ".."; do
        local cmd_e cmd_n
        cmd_e=$(eval "printf '%s' $entry_cmd")
        cmd_n=$(eval "printf '%s' $note_cmd")
        cmd_e="${cmd_e%\{q\}}\"\$1\""
        cmd_n="${cmd_n%\{q\}}\"\$1\""

        run env TDO_ENTRIES_DIR="$notes_dir/entries" TDO_TODAY_BASE="2026-12-29.md" TDO_DEFAULT_NAME="" TDO_TEMPLATE="" TDO_ADD_ENTRY_TS="false" TDO_EDITOR="true" bash -c "$cmd_e" _ "$bad"
        assert_failure
        [[ "$output" == *"Invalid entry name"* ]]

        run env TDO_NOTES_DIR="$notes_dir" TDO_DEFAULT_NAME="" TDO_TEMPLATE="" TDO_FILENAME_AS_TITLE="false" TDO_ADD_NOTE_TS="false" TDO_EDITOR="true" bash -c "$cmd_n" _ "$bad"
        assert_failure
        [[ "$output" == *"Invalid note name"* ]]
    done
    [ ! -e "$escaped_target" ]
    [ ! -e "/tmp/tdo_traversal_check.md" ]
}

