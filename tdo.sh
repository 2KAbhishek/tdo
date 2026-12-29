#!/usr/bin/env bash

INTERACTIVE=false
if [ -t 1 ]; then
    INTERACTIVE=true
fi

display_help() {
    cat <<EOF
tdo: Fast & Simple Note Taking! 📃🚀

Usage: tdo [command | note_path | offset]

Commands:
-c  | --commit  | c  | commit     commits changes in the argument directory
-e  | --entry   | e  | entry      creates/opens journal entry (accepts offset, title, or -m)
      e f       | ef              searches journal entries for argument term
      e list    | el              lists/browses journal entries in reverse chronological order
      e -m      | em              quickly logs a message to today's (or offset) journal entry
-m  | --message | m               quickly adds a todo item to today's (or offset) todo file
-f  | --find    | f  | find       searches for argument term in notes
-n  | --note    | n  | note       creates a new draft note with timestamp title
-t  | --todo    | t  | todo       shows all pending todos (supports -m to add todo)
-p  | --pending | p  | pending    shows the count of pending todos
-h  | --help    | h  | help       shows this help message

Example:
# todos: supports date formats like numbers, tomorrow, next-week, 3-months-ago, etc.
tdo | tdo tomorrow | tdo monday | tdo next-mon | tdo 2-weeks-ago | tdo 2025-07-14
# quick add todo item:
tdo -m "Buy milk" | tdo tomorrow -m "Review pull request"
# journal entries: supports same date formats as todos, plus optional titles
tdo e 1 | tdo e tuesday | tdo e last-tuesday | tdo e 1-month-later
tdo e retro | tdo e tomorrow retro
# quick journal logging:
tdo e -m "Had productive standup" | tdo em "Wrapped up project release"
# search or browse journal entries:
tdo e f standup | tdo ef release | tdo e list | tdo el
# Open or create vim.md in notes/tech/ directory
tdo tech/vim
# search notes with neovim in them
tdo f neovim

Interactive Keys (fzf pickers):
  Enter      open selected note(s)        Tab        multi-select (tdo t / tdo f)
  Ctrl-v     toggle secondary preview*    Ctrl-/     cycle filename / parent / full path*
  Ctrl-r     reload list                  Ctrl-n     create from query (no-match / create mode)
  * requires fzf 0.77+ (older versions use the classic single-preview layout)

For more information, visit https://github.com/2kabhishek/tdo
EOF
}

config_setup() {
    local config_file="$HOME/.config/tdorc"
    # shellcheck source=/dev/null
    [ -f "$config_file" ] && source "$config_file"
    add_entry_timestamp="${ADD_ENTRY_TIMESTAMP:-true}"
    add_new_note_timestamp="${ADD_NEW_NOTE_TIMESTAMP:-false}"
    filename_as_title="${FILE_NAME_AS_TITLE:-false}"
    entry_timestamp_format="${ENTRY_TIMESTAMP_FORMAT:-"## %a, %I:%M %p"}"
    note_timestamp_format="${NOTE_TIMESTAMP_FORMAT:-"## %a. %b %d, %Y - %I:%M %p"}"
}

get_journal_root() {
    local dir="${JOURNAL_DIR:-$NOTES_DIR}"
    dir="${dir%/}"
    if [[ "$dir" =~ /entries$ ]]; then
        echo "${dir%/entries}"
    else
        echo "$dir"
    fi
}

get_entries_dir() {
    local root="${JOURNAL_DIR:-$NOTES_DIR}"
    root="${root%/}"
    if [[ "$root" =~ /entries$ ]]; then
        echo "$root"
    else
        echo "$root/entries"
    fi
}

get_todos_root() {
    local dir="${TODOS_DIR:-$NOTES_DIR}"
    dir="${dir%/}"
    if [[ "$dir" =~ /todos$ ]]; then
        echo "${dir%/todos}"
    else
        echo "$dir"
    fi
}

get_todos_dir() {
    local root="${TODOS_DIR:-$NOTES_DIR}"
    root="${root%/}"
    if [[ "$root" =~ /todos$ ]]; then
        echo "$root"
    else
        echo "$root/todos"
    fi
}

get_template() {
    local type="$1"
    local custom_root="${2:-}"
    if [ -n "$custom_root" ] && [ -f "$custom_root/templates/$type.md" ]; then
        echo "$custom_root/templates/$type.md"
    elif [ -n "$NOTES_DIR" ] && [ -f "$NOTES_DIR/templates/$type.md" ]; then
        echo "$NOTES_DIR/templates/$type.md"
    fi
}

check_command() {
    if ! command -v "$1" &>/dev/null; then
        echo "Error: The $1 command is not available. Make sure it is installed."
        exit 1
    fi
}

check_env() {
    if [ -z "${!1}" ]; then
        echo "Error: The $1 environment variable is not set. Run the install script first."
        exit 1
    fi
}

FZF_VERSION=""

detect_fzf_version() {
    if [ -n "$FZF_VERSION" ]; then
        return 0
    fi
    local raw
    raw=$(fzf --version 2>/dev/null || true)
    FZF_VERSION="${raw%% *}"
    if [[ ! "$FZF_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
        FZF_VERSION="0.0.0"
    fi
}

fzf_at_least() {
    local required="$1"
    detect_fzf_version

    local IFS='.'
    local -a cur_parts=() req_parts=()
    read -r -a cur_parts <<<"$FZF_VERSION"
    read -r -a req_parts <<<"$required"

    local i cur req
    for i in 0 1 2; do
        cur="${cur_parts[$i]:-0}"
        req="${req_parts[$i]:-0}"
        cur=$((10#$cur))
        req=$((10#$req))
        if ((cur > req)); then
            return 0
        elif ((cur < req)); then
            return 1
        fi
    done
    return 0
}

fzf_has_user_color() {
    if [[ "${FZF_DEFAULT_OPTS:-}" == *"--color"* ]]; then
        return 0
    fi
    if [ -n "${FZF_DEFAULT_OPTS_FILE:-}" ] && [ -f "$FZF_DEFAULT_OPTS_FILE" ]; then
        if grep -q -- '--color' "$FZF_DEFAULT_OPTS_FILE" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

fzf_color_opt() {
    if fzf_has_user_color; then
        return 0
    fi
    if fzf_at_least "0.77.0"; then
        printf '%s' "--color=hl:reverse,hl+:bold:reverse,selected-hl:reverse"
    else
        printf '%s' "--color=hl:reverse,hl+:bold:reverse"
    fi
}

fzf_quote() {
    local s="$1"
    printf "'%s'" "${s//\'/\'\\\'\'}"
}

get_fzf_history_file() {
    local picker_name="$1"
    local state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/tdo"
    mkdir -p "$state_dir" 2>/dev/null || return 1
    printf '%s' "$state_dir/history-${picker_name}"
}

tdo_bat_or_cat_cmd() {
    local line_range="${1:-}"
    local range_arg=""
    if [ -n "$line_range" ]; then
        range_arg="--line-range=$line_range "
    fi
    printf 'bash -c '\''if command -v bat >/dev/null 2>&1; then bat --style=numbers --color=always %s-- "$1"; elif command -v batcat >/dev/null 2>&1; then batcat --style=numbers --color=always %s-- "$1"; else cat -- "$1"; fi'\'' _ {}' "$range_arg" "$range_arg"
}

tdo_match_preview_cmd() {
    # Reads TDO_PREVIEW_TERM from the environment of the fzf invocation
    printf '%s' 'bash -c '\''line=$(rg -in -m 1 -- "$TDO_PREVIEW_TERM" "$1" 2>/dev/null | cut -d: -f1); if [[ "$line" =~ ^[0-9]+$ ]] && [ "$line" -gt 0 ]; then start=1; [ "$line" -gt 15 ] && start=$((line - 15)); end=$((start + 500)); if command -v bat >/dev/null 2>&1; then bat --style=numbers --color=always --highlight-line "$line" --line-range="${start}:${end}" -- "$1"; elif command -v batcat >/dev/null 2>&1; then batcat --style=numbers --color=always --highlight-line "$line" --line-range="${start}:${end}" -- "$1"; else awk -v s="$start" -v e="$end" -v h="$line" "NR>=s && NR<=e { printf \"%s %5d  %s\\n\", (NR==h ? \">\" : \" \"), NR, \$0 }" "$1"; fi; else if command -v bat >/dev/null 2>&1; then bat --style=numbers --color=always --line-range=:500 -- "$1"; elif command -v batcat >/dev/null 2>&1; then batcat --style=numbers --color=always --line-range=:500 -- "$1"; else head -n 500 -- "$1"; fi; fi'\'' _ {}'
}

tdo_matches_preview2_cmd() {
    # Reads TDO_PREVIEW_TERM from the environment of the fzf invocation
    printf '%s' 'bash -c '\''rg -in -C 2 --color=always -- "$TDO_PREVIEW_TERM" "$1" || echo "No matches"'\'' _ {}'
}

tdo_outline_preview_cmd() {
    printf '%s' 'bash -c '\''rg -n --color=always -e "^#|\[\s\]" -- "$1" || echo "No headings or open todos"'\'' _ {}'
}

build_fzf_footer() {
    local base="$1"
    local has_reload="$2"
    local has_preview2="$3"
    local has_history="${4:-false}"
    if ! fzf_at_least "0.77.0"; then
        if [ "$has_reload" = "true" ]; then
            printf '%s · ^r 󰑓 reload' "$base"
        else
            printf '%s' "$base"
        fi
        return 0
    fi
    if [[ "$base" == *"multi"* ]]; then
        printf '%s\n%s' \
            '󰌑  open  · 󰌒  multi · ^r 󰑓 reload' \
            '^/ 󰉋 path · ^v  pane · ^p/^n 󰋚 hist'
    elif [[ "$base" == *"new"* ]]; then
        printf '%s\n%s' \
            '󰌑  open  · ^n 󰐕 new  · ^r 󰑓 reload' \
            '^/ 󰉋 path · ^v  pane'
    elif [ "$has_history" = "true" ]; then
        printf '%s\n%s' \
            '󰌑  open  · ^r 󰑓 reload' \
            '^/ 󰉋 path · ^v  pane   · ^p/^n 󰋚 hist'
    elif [ "$has_preview2" = "true" ]; then
        printf '%s\n%s' \
            '󰌑  open  · ^r 󰑓 reload' \
            '^/ 󰉋 path · ^v  pane'
    else
        printf '%s\n%s' \
            '󰌑  open  · ^r 󰑓 reload' \
            '^/ 󰉋 path'
    fi
}

run_fzf() {
    local scheme=""
    local ghost=""
    local header=""
    local footer=""
    local preview=""
    local preview_label=""
    local preview2=""
    local preview2_label=""
    local reload_cmd=""
    local history_name=""
    local multi=false
    local -a extra_binds=()

    while [ $# -gt 0 ]; do
        case "$1" in
        --scheme)
            scheme="$2"
            shift 2
            ;;
        --ghost)
            ghost="$2"
            shift 2
            ;;
        --header)
            header="$2"
            shift 2
            ;;
        --footer)
            footer="$2"
            shift 2
            ;;
        --preview)
            preview="$2"
            shift 2
            ;;
        --preview-label)
            preview_label="$2"
            shift 2
            ;;
        --preview2)
            preview2="$2"
            shift 2
            ;;
        --preview2-label)
            preview2_label="$2"
            shift 2
            ;;
        --reload)
            reload_cmd="$2"
            shift 2
            ;;
        --history)
            history_name="$2"
            shift 2
            ;;
        --multi)
            multi=true
            shift
            ;;
        --bind)
            extra_binds+=("$2")
            shift 2
            ;;
        *)
            shift
            ;;
        esac
    done

    local is_modern=false
    if fzf_at_least "0.77.0"; then
        is_modern=true
    fi

    local -a opts=(--delimiter / --with-nth -1 --preview-window="right:60%:wrap")
    local color_opt
    color_opt=$(fzf_color_opt)
    [ -n "$color_opt" ] && opts+=("$color_opt")

    if $is_modern && [ -n "$scheme" ]; then
        opts+=(--scheme="$scheme")
    fi

    if $is_modern; then
        opts+=(--highlight-line --list-border=rounded --preview-window="right:60%:wrap:border-rounded")
    fi

    if $multi; then
        opts+=(--multi)
    fi

    if $is_modern && [ -n "$ghost" ]; then
        opts+=(--ghost="$ghost")
    fi

    if [ -n "$header" ]; then
        opts+=(--header="$header")
    fi

    if [ -n "$preview" ]; then
        opts+=(--preview "$preview")
    fi

    if $is_modern && [ -n "$preview_label" ]; then
        opts+=(--preview-label "$preview_label")
    fi

    local has_preview2=false
    if $is_modern && [ -n "$preview2" ]; then
        has_preview2=true
        opts+=(--preview2 "$preview2" --preview2-window="40%:wrap:border-rounded")
        if [ -n "$preview2_label" ]; then
            opts+=(--preview2-label "$preview2_label")
        fi
        opts+=(--bind "ctrl-v:toggle-preview2")
    fi

    if $is_modern; then
        opts+=(--bind "ctrl-/:change-with-nth(-1|-2,-1|..)")
    fi

    if [ -n "$reload_cmd" ]; then
        local refresh_suffix="+refresh-preview"
        if $has_preview2; then
            refresh_suffix="+refresh-preview+refresh-preview2"
        fi
        opts+=(--bind "ctrl-r:reload($reload_cmd)$refresh_suffix")
    fi

    if [ -n "$history_name" ]; then
        local hist_file
        if hist_file=$(get_fzf_history_file "$history_name"); then
            opts+=(--history="$hist_file")
        fi
    fi

    if $is_modern && [ -n "$footer" ]; then
        opts+=(--footer="$footer" --footer-border=inline)
    fi

    if [ ${#extra_binds[@]} -gt 0 ]; then
        local b
        for b in "${extra_binds[@]}"; do
            opts+=(--bind "$b")
        done
    fi

    fzf "${opts[@]}"
}

commit_changes() {
    cd "${1-$PWD}" || return
    if [ -d ".git" ] || git rev-parse --git-dir >/dev/null 2>&1; then
        if [ -n "$(git status --porcelain)" ]; then
            timestamp=$(date +'%d %b %H:%M')
            git pull --rebase --autostash >/dev/null 2>&1 &
            git add .
            git commit -m "$timestamp" >/dev/null 2>&1 &
        fi
    fi
    cd - >/dev/null || return
}

get_date_command() {
    if [ "$(uname)" = "Darwin" ]; then
        check_command "gdate"
        echo "gdate"
    else
        echo "date"
    fi
}

days_to_weekday() {
    local target_day="$1"
    local date_cmd
    date_cmd=$(get_date_command)
    local current_day
    current_day=$($date_cmd +%w)

    echo $((target_day - current_day))
}

calculate_date_offset() {
    local value="$1"
    local unit="$2" # "months" or "years"
    local sign="$3" # "+" or "-"

    local date_cmd
    date_cmd=$(get_date_command)
    local target_date
    target_date=$($date_cmd -d "${sign}${value} ${unit}" +'%Y-%m-%d')
    local current_date
    current_date=$($date_cmd +'%Y-%m-%d')
    # Compare calendar dates in UTC so daylight-saving transitions do not
    # turn a calendar day into 23 or 25 hours during the offset calculation.
    local target_epoch current_epoch
    target_epoch=$(TZ=UTC0 "$date_cmd" -d "$target_date" +%s)
    current_epoch=$(TZ=UTC0 "$date_cmd" -d "$current_date" +%s)
    echo $(((target_epoch - current_epoch) / 86400))
}

parse_natural_date() {
    local input="$1"
    local lower_input
    lower_input=$(echo "$input" | tr '[:upper:]' '[:lower:]')

    case "$lower_input" in
    "today") echo "0" ;;
    "tomorrow") echo "1" ;;
    "yesterday") echo "-1" ;;

    "sunday" | "sun") days_to_weekday 0 ;;
    "monday" | "mon") days_to_weekday 1 ;;
    "tuesday" | "tue") days_to_weekday 2 ;;
    "wednesday" | "wed") days_to_weekday 3 ;;
    "thursday" | "thu") days_to_weekday 4 ;;
    "friday" | "fri") days_to_weekday 5 ;;
    "saturday" | "sat") days_to_weekday 6 ;;

    "next-sunday" | "next-sun") echo $(($(days_to_weekday 0) + 7)) ;;
    "next-monday" | "next-mon") echo $(($(days_to_weekday 1) + 7)) ;;
    "next-tuesday" | "next-tue") echo $(($(days_to_weekday 2) + 7)) ;;
    "next-wednesday" | "next-wed") echo $(($(days_to_weekday 3) + 7)) ;;
    "next-thursday" | "next-thu") echo $(($(days_to_weekday 4) + 7)) ;;
    "next-friday" | "next-fri") echo $(($(days_to_weekday 5) + 7)) ;;
    "next-saturday" | "next-sat") echo $(($(days_to_weekday 6) + 7)) ;;

    "last-sunday" | "last-sun") echo $(($(days_to_weekday 0) - 7)) ;;
    "last-monday" | "last-mon") echo $(($(days_to_weekday 1) - 7)) ;;
    "last-tuesday" | "last-tue") echo $(($(days_to_weekday 2) - 7)) ;;
    "last-wednesday" | "last-wed") echo $(($(days_to_weekday 3) - 7)) ;;
    "last-thursday" | "last-thu") echo $(($(days_to_weekday 4) - 7)) ;;
    "last-friday" | "last-fri") echo $(($(days_to_weekday 5) - 7)) ;;
    "last-saturday" | "last-sat") echo $(($(days_to_weekday 6) - 7)) ;;

    "next-week") echo "7" ;;
    "last-week") echo "-7" ;;
    "next-month") echo "30" ;;
    "last-month") echo "-30" ;;
    "last-year") echo "-365" ;;
    "next-year") echo "365" ;;

    # Programmatic patterns (handle both singular and plural)
    [0-9]*-week-later | [0-9]*-weeks-later)
        local weeks="${lower_input%-week*-later}"
        [[ "$weeks" =~ ^[0-9]+$ ]] && echo $((weeks * 7))
        ;;
    [0-9]*-week-ago | [0-9]*-weeks-ago)
        local weeks="${lower_input%-week*-ago}"
        [[ "$weeks" =~ ^[0-9]+$ ]] && echo $((weeks * -7))
        ;;
    [0-9]*-month-later | [0-9]*-months-later)
        local months="${lower_input%-month*-later}"
        [[ "$months" =~ ^[0-9]+$ ]] && calculate_date_offset "$months" "months" "+"
        ;;
    [0-9]*-month-ago | [0-9]*-months-ago)
        local months="${lower_input%-month*-ago}"
        [[ "$months" =~ ^[0-9]+$ ]] && calculate_date_offset "$months" "months" "-"
        ;;
    [0-9]*-year-later | [0-9]*-years-later)
        local years="${lower_input%-year*-later}"
        [[ "$years" =~ ^[0-9]+$ ]] && calculate_date_offset "$years" "years" "+"
        ;;
    [0-9]*-year-ago | [0-9]*-years-ago)
        local years="${lower_input%-year*-ago}"
        [[ "$years" =~ ^[0-9]+$ ]] && calculate_date_offset "$years" "years" "-"
        ;;

    *) echo "$input" ;;
    esac
}

generate_file_path() {
    local input="${1:-0}"
    local offset

    offset=$(parse_natural_date "$input")

    if [ "$offset" = "$input" ]; then
        if [[ "$input" =~ ^[0-9-]+$ ]]; then
            offset="$input"
        else
            return 1
        fi
    fi

    date_cmd=$(get_date_command)
    if [[ "$offset" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        year=$($date_cmd -d "$offset" +'%Y')
        month=$($date_cmd -d "$offset" +'%m')
        day=$($date_cmd -d "$offset" +'%d')
    else
        year=$($date_cmd -d "$offset days" +'%Y')
        month=$($date_cmd -d "$offset days" +'%m')
        day=$($date_cmd -d "$offset days" +'%d')
    fi
    file_name="${year}-${month}-${day}.md"
    echo "$year/$month/$file_name"
}

generate_entry_file_path() {
    local date_input="${1:-0}"
    local title="${2:-}"
    local base_path

    if ! base_path=$(generate_file_path "$date_input"); then
        return 1
    fi

    if [ -n "$title" ]; then
        title="${title%.md}"
        title=$(echo "$title" | tr ' ' '-')
        echo "${base_path%.md}-${title}.md"
    else
        echo "$base_path"
    fi
}

create_file() {
    file_path="$1"
    template_path="$2"

    if [ ! -f "$file_path" ]; then
        mkdir -p "$(dirname "$file_path")"
        [ -f "$template_path" ] && cp "$template_path" "$file_path"
    fi
}

add_timestamp() {
    local file_path="$1"
    local time_format="${2:-## %a, %I:%M %p}"
    local timestamp
    timestamp=$(date +"$time_format")

    if [ -f "$file_path" ]; then
        local last_line
        last_line=$(grep -v '^[[:space:]]*$' "$file_path" 2>/dev/null | tail -n 1)
        if [ "$last_line" = "$timestamp" ]; then
            return 0
        fi
    fi
    echo -e "\n$timestamp\n" >>"$file_path"
}

write_file() {
    local file_path="$1"
    local root="$2"
    local cursor_cmd="${3:-}"

    if $INTERACTIVE; then
        cd "$root" || return
        # shellcheck disable=SC2153
        if [ -n "$cursor_cmd" ] && [[ "$EDITOR" == "vim" || "$EDITOR" == "nvim" ]]; then
            $EDITOR "$cursor_cmd" "$file_path"
        else
            "$EDITOR" "$file_path"
        fi
        commit_changes "$(dirname "$file_path")"
    else
        echo "$file_path" && exit 0
    fi
}

find_note() {
    local root="$NOTES_DIR"
    local term="${1:-}"

    local todo_cmd=''
    if [[ "$EDITOR" == "vim" || "$EDITOR" == "nvim" ]] && [ -n "$term" ]; then
        todo_cmd="+'/$term' +'norm! n'"
    fi
    local editor="$EDITOR $todo_cmd"

    local search_dirs=("$root")
    if [ -n "$TODOS_DIR" ] && [ "$TODOS_DIR" != "$NOTES_DIR" ] && [ -d "$TODOS_DIR" ]; then
        search_dirs+=("$TODOS_DIR")
    fi

    if $INTERACTIVE; then
        cd "$root" || return
        local quoted_dirs=""
        local d
        for d in "${search_dirs[@]}"; do
            quoted_dirs="$quoted_dirs $(fzf_quote "$d")"
        done
        local quoted_term
        quoted_term=$(fzf_quote "$term")
        local reload_cmd="(rg -li --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' --sort path -- $quoted_term$quoted_dirs || true) | sort"
        local preview_cmd preview2_cmd preview2_label header ghost footer
        if [ -n "$term" ]; then
            preview_cmd=$(tdo_match_preview_cmd)
            preview2_cmd=$(tdo_matches_preview2_cmd)
            preview2_label="  Matches "
            header="󰈙 Note Search: '$term'"
            ghost="Filter matching notes..."
        else
            preview_cmd=$(tdo_bat_or_cat_cmd)
            preview2_cmd=$(tdo_outline_preview_cmd)
            preview2_label=" 󰉿 Outline "
            header="󰈙 All Notes"
            ghost="Filter notes..."
        fi
        footer=$(build_fzf_footer "󰌑  open · 󰌒  multi" "true" "true" "true")
        (
            export TDO_PREVIEW_TERM="$term"
            (rg -li --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' --sort path -- "$term" "${search_dirs[@]}" || true) | sort |
                run_fzf \
                    --scheme path \
                    --multi \
                    --history "find-note" \
                    --ghost "$ghost" \
                    --header "$header" \
                    --footer "$footer" \
                    --preview "$preview_cmd" \
                    --preview-label " 󰈙 Note " \
                    --preview2 "$preview2_cmd" \
                    --preview2-label "$preview2_label" \
                    --reload "$reload_cmd" \
                    --bind "enter:execute($editor {+})"
        )
        commit_changes "$root"
    else
        (rg -li --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' --sort path "$term" "${search_dirs[@]}" || true) | sed 's|.*/||' | sort
    fi
}

count_pending_todos() {
    local root="${TODOS_DIR:-$NOTES_DIR}"
    local count
    count=$(rg --count-matches --no-filename --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' '\[ \]' "$root" | awk '{s+=$1} END {print +s}')
    echo "${count}"
}

pending_todos() {
    local todo_cmd=''
    if [ "$EDITOR" = "vim" ] || [ "$EDITOR" = "nvim" ]; then
        todo_cmd="+'/ ]' +'norm! n'"
    fi
    local editor="$EDITOR $todo_cmd"

    local root="${TODOS_DIR:-$NOTES_DIR}"

    if $INTERACTIVE; then
        cd "$root" || return
        local quoted_root
        quoted_root=$(fzf_quote "$root")
        local reload_cmd="(rg -l --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' '\[ \]' $quoted_root || true) | sort"
        local refresh_suffix="+refresh-preview"
        if fzf_at_least "0.77.0"; then
            refresh_suffix="+refresh-preview+refresh-preview2"
        fi
        local preview2_cmd footer
        preview2_cmd=$(tdo_bat_or_cat_cmd ":500")
        footer=$(build_fzf_footer "󰌑  open · 󰌒  multi" "true" "true" "true")
        (rg -l --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' '\[ \]' "$root" || true) | sort |
            run_fzf \
                --scheme path \
                --multi \
                --history "pending-todos" \
                --ghost "Filter notes with open todos..." \
                --header " Pending Todos" \
                --footer "$footer" \
                --preview 'rg -n --color=always -e "\[ \]" -- {}' \
                --preview-label "  Open Todos " \
                --preview2 "$preview2_cmd" \
                --preview2-label " 󰈙 Note " \
                --reload "$reload_cmd" \
                --bind "enter:execute($editor {+})+reload($reload_cmd)$refresh_suffix"
        commit_changes "$root"
    else
        (rg -l --glob '*.md' --glob '!**/templates/*' --glob '!**/entries/*' --glob '!**/journal/*' '\[ \]' "$root" || true) | sed 's|.*/||' | sort
    fi
}

new_note() {
    local root="$NOTES_DIR"
    local note_file="$root/notes/$1.md"
    local template
    template=$(get_template "note" "$root")
    if [ ! -f "$note_file" ]; then
        create_file "$note_file" "$template"
        $filename_as_title && echo -e "# $1" >>"$note_file"
        $add_new_note_timestamp && add_timestamp "$note_file" "$note_timestamp_format"
    fi
    write_file "$note_file" "$root"
}

draft_note() {
    local title
    title='drafts/'$(date +'%m-%d-%H-%M-%S')
    new_note "$title"
}

quick_entry() {
    local message="$1"
    local date_input="${2:-0}"
    local title="${3:-}"
    local entries_dir
    local journal_root
    local file_path

    if [ -z "$message" ]; then
        echo "Error: Message cannot be empty for quick entry (-m)." >&2
        return 1
    fi

    entries_dir=$(get_entries_dir)
    journal_root=$(get_journal_root)

    if ! generate_file_path "$date_input" >/dev/null 2>&1; then
        title="$date_input"
        date_input="0"
    fi

    if [ -n "$title" ]; then
        file_path=$(generate_entry_file_path "$date_input" "$title")
    else
        file_path=$(generate_file_path "$date_input")
    fi

    local entry_file="$entries_dir/$file_path"
    local template
    template=$(get_template "entry" "$journal_root")

    create_file "$entry_file" "$template"
    $add_entry_timestamp && add_timestamp "$entry_file" "$entry_timestamp_format"

    local formatted_message="$message"
    if [[ ! "$formatted_message" =~ ^[-*#] ]]; then
        formatted_message="- $formatted_message"
    fi

    echo "$formatted_message" >>"$entry_file"
    commit_changes "$(dirname "$entry_file")"

    if $INTERACTIVE; then
        echo "Logged entry: $message"
    else
        echo "$entry_file"
        [[ "${BATS_TESTING:-}" != "true" ]] && exit 0
        return 0
    fi
}

quick_todo() {
    local message="$1"
    local date_input="${2:-0}"
    local todos_dir
    local todos_root
    local file_path

    if [ -z "$message" ]; then
        echo "Error: Message cannot be empty for quick todo (-m)." >&2
        return 1
    fi

    todos_dir=$(get_todos_dir)
    todos_root=$(get_todos_root)

    if ! file_path=$(generate_file_path "$date_input"); then
        file_path=$(generate_file_path "0")
    fi

    local todo_file="$todos_dir/$file_path"
    local template
    template=$(get_template "todo" "$todos_root")

    create_file "$todo_file" "$template"

    local formatted_message="$message"
    if [[ ! "$formatted_message" =~ ^[-*] ]] && [[ ! "$formatted_message" =~ ^\[[[:space:]xX]?\] ]]; then
        formatted_message="- [ ] $formatted_message"
    elif [[ ! "$formatted_message" =~ ^[-*] ]]; then
        formatted_message="- $formatted_message"
    fi

    echo "$formatted_message" >>"$todo_file"
    commit_changes "$(dirname "$todo_file")"

    if $INTERACTIVE; then
        echo "Added todo: $message"
    else
        echo "$todo_file"
        [[ "${BATS_TESTING:-}" != "true" ]] && exit 0
        return 0
    fi
}

list_entries() {
    local entries_dir
    local journal_root
    entries_dir=$(get_entries_dir)
    journal_root=$(get_journal_root)

    if [ ! -d "$entries_dir" ]; then
        return 0
    fi

    local editor="$EDITOR"

    if $INTERACTIVE; then
        cd "$journal_root" || return
        local quoted_entries
        quoted_entries=$(fzf_quote "$entries_dir")
        local reload_cmd="find $quoted_entries -type f -name '*.md' -not -path '*/.*' | sort -r"
        local preview_cmd preview2_cmd footer
        preview_cmd=$(tdo_bat_or_cat_cmd ":500")
        preview2_cmd=$(tdo_outline_preview_cmd)
        footer=$(build_fzf_footer "󰌑  open" "true" "true" "true")
        find "$entries_dir" -type f -name '*.md' -not -path '*/.*' | sort -r |
            run_fzf \
                --scheme history \
                --history "list-entries" \
                --ghost "Filter journal entries..." \
                --header "󰃭 Journal Entries" \
                --footer "$footer" \
                --preview "$preview_cmd" \
                --preview-label " 󰃭 Entry " \
                --preview2 "$preview2_cmd" \
                --preview2-label " 󰉿 Outline " \
                --reload "$reload_cmd" \
                --bind "enter:execute($editor {})"
        commit_changes "$entries_dir"
    else
        find "$entries_dir" -type f -name '*.md' -not -path '*/.*' | sed 's|.*/||' | sort -r
    fi
}

find_entry() {
    local term="$1"
    local entries_dir
    local journal_root
    entries_dir=$(get_entries_dir)
    journal_root=$(get_journal_root)

    if [ ! -d "$entries_dir" ]; then
        return 0
    fi

    if [ -z "$term" ]; then
        list_entries
        return 0
    fi

    local todo_cmd=''
    if [[ "$EDITOR" == "vim" || "$EDITOR" == "nvim" ]] && [ -n "$term" ]; then
        todo_cmd="+'/$term' +'norm! n'"
    fi
    local editor="$EDITOR $todo_cmd"

    if $INTERACTIVE; then
        cd "$journal_root" || return
        local quoted_entries quoted_term
        quoted_entries=$(fzf_quote "$entries_dir")
        quoted_term=$(fzf_quote "$term")
        local reload_cmd="(rg -li --sort path -- $quoted_term $quoted_entries || true) | sort -r"
        local preview_cmd preview2_cmd footer
        preview_cmd=$(tdo_match_preview_cmd)
        preview2_cmd=$(tdo_matches_preview2_cmd)
        footer=$(build_fzf_footer "󰌑  open" "true" "true" "true")
        (
            export TDO_PREVIEW_TERM="$term"
            (rg -li --sort path -- "$term" "$entries_dir" || true) | sort -r |
                run_fzf \
                    --scheme history \
                    --history "find-entry" \
                    --ghost "Filter matching entries..." \
                    --header "󰃭 Journal Search: '$term'" \
                    --footer "$footer" \
                    --preview "$preview_cmd" \
                    --preview-label " 󰃭 Entry " \
                    --preview2 "$preview2_cmd" \
                    --preview2-label "  Matches " \
                    --reload "$reload_cmd" \
                    --bind "enter:execute($editor {})"
        )
        commit_changes "$entries_dir"
    else
        (rg -li --sort path "$term" "$entries_dir" || true) | sed 's|.*/||' | sort -r
    fi
}

find_or_create_entry() {
    local title="$1"
    local entries_dir
    local journal_root
    local template
    entries_dir=$(get_entries_dir)
    journal_root=$(get_journal_root)
    template=$(get_template "entry" "$journal_root")

    if [ -f "$entries_dir/$title" ]; then
        write_file "$entries_dir/$title" "$journal_root" "+$"
        return
    fi

    local matching_entries=""
    if [ -d "$entries_dir" ]; then
        matching_entries=$(find "$entries_dir" -type f -not -path '*/\.*' -iname "*$title*")
    fi

    local today_path
    today_path=$(generate_entry_file_path "0" "$title")
    local new_entry_file="$entries_dir/$today_path"

    if [ -z "$matching_entries" ]; then
        create_file "$new_entry_file" "$template"
        $add_entry_timestamp && add_timestamp "$new_entry_file" "$entry_timestamp_format"
        write_file "$new_entry_file" "$journal_root" "+$"
    else
        if $INTERACTIVE; then
            cd "$journal_root" || return
            local match_count
            match_count=$(echo "$matching_entries" | wc -l)
            if [ "$match_count" -eq 1 ]; then
                $EDITOR "+$" "$matching_entries"
            else
                local quoted_entries quoted_pattern reload_cmd refresh_suffix
                quoted_entries=$(fzf_quote "$entries_dir")
                quoted_pattern=$(fzf_quote "*$title*")
                reload_cmd="find $quoted_entries -type f -not -path '*/\.*' -iname $quoted_pattern | sort -r"
                refresh_suffix="+refresh-preview"
                if fzf_at_least "0.77.0"; then
                    refresh_suffix="+refresh-preview+refresh-preview2"
                fi
                local today_base preview_cmd preview2_cmd footer create_entry_cmd
                today_base=$(generate_file_path "0")
                preview_cmd=$(tdo_bat_or_cat_cmd ":500")
                preview2_cmd=$(tdo_outline_preview_cmd)
                footer=$(build_fzf_footer "󰌑  open · ^n 󰐕 new" "true" "true" "false")
                create_entry_cmd='bash -c '\''name="$1"; [ -z "$name" ] && name="$TDO_DEFAULT_NAME"; name="${name%.md}"; name=$(printf "%s" "$name" | tr " " "-"); case "$name" in /*|..|../*|*/..|*/../*) printf "Invalid entry name: %s\n" "$name" >&2; [ -t 0 ] && read -r -p "Press Enter..." || true; exit 1 ;; esac; if [ -n "$name" ]; then file="$TDO_ENTRIES_DIR/${TDO_TODAY_BASE%.md}-${name}.md"; else file="$TDO_ENTRIES_DIR/$TDO_TODAY_BASE"; fi; if [ ! -f "$file" ]; then mkdir -p "$(dirname "$file")"; [ -f "$TDO_TEMPLATE" ] && cp "$TDO_TEMPLATE" "$file"; if [ "$TDO_ADD_ENTRY_TS" = "true" ]; then printf "\n%s\n\n" "$(date +"$TDO_ENTRY_TS_FMT")" >>"$file"; fi; fi; $TDO_EDITOR "+$" "$file"'\'' _ {q}'
                local -a extra_binds=(
                    --bind "enter:execute($EDITOR +$ {})"
                    --bind "ctrl-n:execute($create_entry_cmd)+reload($reload_cmd)$refresh_suffix"
                )
                if fzf_at_least "0.77.0"; then
                    extra_binds+=(
                        --bind 'zero:bg-transform-footer:bash -c '\''q="$1"; [ -z "$q" ] && q="$TDO_DEFAULT_NAME"; q="${q%.md}"; printf "󰈢 No match · ^n 󰐕 new entry %s\n" "${q:-today}"'\'' _ {q}'
                        --bind 'result:bg-transform:bash -c '\''[ "${FZF_MATCH_COUNT:-0}" -gt 0 ] && printf "change-footer:%s\n" "$TDO_FOOTER" || true'\'''
                    )
                fi
                (
                    export TDO_ENTRIES_DIR="$entries_dir"
                    export TDO_DEFAULT_NAME="$title"
                    export TDO_TODAY_BASE="$today_base"
                    export TDO_TEMPLATE="$template"
                    export TDO_EDITOR="$EDITOR"
                    export TDO_ADD_ENTRY_TS="$add_entry_timestamp"
                    export TDO_ENTRY_TS_FMT="$entry_timestamp_format"
                    export TDO_FOOTER="$footer"
                    find "$entries_dir" -type f -not -path '*/\.*' -iname "*$title*" | sort -r |
                        run_fzf \
                            --scheme history \
                            --ghost "Filter entries or type title + Ctrl-n..." \
                            --header "󰃭 ^n 󰐕 Create today's entry '$title'" \
                            --footer "$footer" \
                            --preview "$preview_cmd" \
                            --preview-label " 󰃭 Entry " \
                            --preview2 "$preview2_cmd" \
                            --preview2-label " 󰉿 Outline " \
                            --reload "$reload_cmd" \
                            "${extra_binds[@]}"
                )
            fi
            commit_changes "$entries_dir"
        else
            echo "$matching_entries" | sed 's|.*/||' | sort -r
        fi
    fi
}

new_todo() {
    local has_msg=false
    local msg=""
    local remaining=()
    while [ $# -gt 0 ]; do
        if [ "$1" = "-m" ]; then
            has_msg=true
            msg="$2"
            shift 2
        else
            remaining+=("$1")
            shift
        fi
    done

    if $has_msg; then
        quick_todo "$msg" "${remaining[0]:-0}"
        return
    fi

    local todos_dir
    local todos_root
    local file_path
    todos_dir=$(get_todos_dir)
    todos_root=$(get_todos_root)

    local arg1="${remaining[0]:-}"

    if ! file_path=$(generate_file_path "$arg1"); then
        find_or_create_note "$arg1"
        return
    fi

    local todo_file="$todos_dir/$file_path"
    local template
    template=$(get_template "todo" "$todos_root")
    create_file "$todo_file" "$template"
    write_file "$todo_file" "$todos_root"
}

new_entry() {
    local has_msg=false
    local msg=""
    local remaining=()
    while [ $# -gt 0 ]; do
        if [ "$1" = "-m" ]; then
            has_msg=true
            msg="$2"
            shift 2
        else
            remaining+=("$1")
            shift
        fi
    done

    if $has_msg; then
        quick_entry "$msg" "${remaining[0]:-0}" "${remaining[1]:-}"
        return
    fi

    case "${remaining[0]:-}" in
    -f | --find | f | find)
        find_entry "${remaining[@]:1}"
        return
        ;;
    -l | --list | l | list | ls)
        list_entries
        return
        ;;
    esac

    local entries_dir
    local journal_root
    local file_path
    entries_dir=$(get_entries_dir)
    journal_root=$(get_journal_root)

    local arg1="${remaining[0]:-}"
    local arg2="${remaining[1]:-}"

    if file_path=$(generate_file_path "$arg1"); then
        if [ -n "$arg2" ]; then
            file_path=$(generate_entry_file_path "$arg1" "$arg2")
        fi
        local entry_file="$entries_dir/$file_path"
        local template
        template=$(get_template "entry" "$journal_root")
        create_file "$entry_file" "$template"
        $add_entry_timestamp && add_timestamp "$entry_file" "$entry_timestamp_format"
        write_file "$entry_file" "$journal_root" "+$"
        return
    fi

    find_or_create_entry "$arg1"
}

find_or_create_note() {
    root="$NOTES_DIR"

    if [ -f "$root/$1" ]; then
        write_file "$root/$1" "$root"
        return
    fi

    note_file="$root/notes/$1.md"
    template="$root/templates/note.md"
    local search_dirs=("$root")
    if [ -n "$TODOS_DIR" ] && [ "$TODOS_DIR" != "$NOTES_DIR" ] && [ -d "$TODOS_DIR" ]; then
        search_dirs+=("$TODOS_DIR")
    fi
    notes=$(find "${search_dirs[@]}" -type f -not -path '*/\.*' -not -path '*/templates/*' -not -path '*/entries/*' -not -path '*/journal/*' -iname "*$1*")

    if [ -z "$notes" ]; then
        new_note "$1"
    else
        if $INTERACTIVE; then
            cd "$root" || return
            if [ "$(echo "$notes" | wc -l)" -eq 1 ]; then
                $EDITOR "$notes"
            else
                local quoted_dirs=""
                local d
                for d in "${search_dirs[@]}"; do
                    quoted_dirs="$quoted_dirs $(fzf_quote "$d")"
                done
                local quoted_pattern reload_cmd refresh_suffix
                quoted_pattern=$(fzf_quote "*$1*")
                reload_cmd="find $quoted_dirs -type f -not -path '*/\.*' -not -path '*/templates/*' -not -path '*/entries/*' -not -path '*/journal/*' -iname $quoted_pattern | sort"
                refresh_suffix="+refresh-preview"
                if fzf_at_least "0.77.0"; then
                    refresh_suffix="+refresh-preview+refresh-preview2"
                fi
                local note_template preview_cmd preview2_cmd footer create_note_cmd
                note_template=$(get_template "note" "$root")
                preview_cmd=$(tdo_bat_or_cat_cmd ":500")
                preview2_cmd=$(tdo_outline_preview_cmd)
                footer=$(build_fzf_footer "󰌑  open · ^n 󰐕 new" "true" "true" "false")
                create_note_cmd='bash -c '\''name="$1"; [ -z "$name" ] && name="$TDO_DEFAULT_NAME"; name="${name%.md}"; case "$name" in /*|..|../*|*/..|*/../*) printf "Invalid note name: %s\n" "$name" >&2; [ -t 0 ] && read -r -p "Press Enter..." || true; exit 1 ;; esac; file="$TDO_NOTES_DIR/notes/$name.md"; if [ ! -f "$file" ]; then mkdir -p "$(dirname "$file")"; [ -f "$TDO_TEMPLATE" ] && cp "$TDO_TEMPLATE" "$file"; [ "$TDO_FILENAME_AS_TITLE" = "true" ] && printf "# %s\n" "$name" >>"$file"; if [ "$TDO_ADD_NOTE_TS" = "true" ]; then printf "\n%s\n\n" "$(date +"$TDO_NOTE_TS_FMT")" >>"$file"; fi; fi; $TDO_EDITOR "$file"'\'' _ {q}'
                local -a extra_binds=(
                    --bind "enter:execute($EDITOR {})"
                    --bind "ctrl-n:execute($create_note_cmd)+reload($reload_cmd)$refresh_suffix"
                )
                if fzf_at_least "0.77.0"; then
                    extra_binds+=(
                        --bind 'zero:bg-transform-footer:bash -c '\''q="$1"; [ -z "$q" ] && q="$TDO_DEFAULT_NAME"; q="${q%.md}"; printf "󰈢 No match · ^n 󰐕 new %s.md\n" "$q"'\'' _ {q}'
                        --bind 'result:bg-transform:bash -c '\''[ "${FZF_MATCH_COUNT:-0}" -gt 0 ] && printf "change-footer:%s\n" "$TDO_FOOTER" || true'\'''
                    )
                fi
                (
                    export TDO_NOTES_DIR="$root"
                    export TDO_DEFAULT_NAME="$1"
                    export TDO_TEMPLATE="$note_template"
                    export TDO_EDITOR="$EDITOR"
                    export TDO_FILENAME_AS_TITLE="$filename_as_title"
                    export TDO_ADD_NOTE_TS="$add_new_note_timestamp"
                    export TDO_NOTE_TS_FMT="$note_timestamp_format"
                    export TDO_FOOTER="$footer"
                    find "${search_dirs[@]}" -type f -not -path '*/\.*' -not -path '*/templates/*' -not -path '*/entries/*' -not -path '*/journal/*' -iname "*$1*" | sort |
                        run_fzf \
                            --scheme path \
                            --ghost "Filter notes or type name + Ctrl-n..." \
                            --header "󰈙 ^n 󰐕 Create '$1.md'" \
                            --footer "$footer" \
                            --preview "$preview_cmd" \
                            --preview-label " 󰈙 Note " \
                            --preview2 "$preview2_cmd" \
                            --preview2-label " 󰉿 Outline " \
                            --reload "$reload_cmd" \
                            "${extra_binds[@]}"
                )
            fi
            commit_changes "$root"
        else
            echo "$notes" | sed 's|.*/||' | sort
        fi
    fi
}

main() {
    check_command "rg"
    check_command "fzf"
    config_setup
    check_env "NOTES_DIR"

    case "$1" in
    -c | --commit | c | commit) commit_changes "$(dirname "$2")" ;;
    -e | --entry | e | entry)
        shift
        new_entry "$@"
        ;;
    ef)
        shift
        find_entry "$@"
        ;;
    el)
        shift
        list_entries "$@"
        ;;
    em)
        shift
        quick_entry "$@"
        ;;
    -m | --message)
        shift
        quick_todo "$@"
        ;;
    -f | --find | f | find)
        shift
        find_note "$@"
        ;;
    -h | --help | h | help) display_help ;;
    -n | --note | n | note) draft_note ;;
    -t | --todo | t | todo)
        shift
        if [ "$1" = "-m" ]; then
            quick_todo "$2" "$3"
        else
            pending_todos
        fi
        ;;
    -p | --pending | p | pending) count_pending_todos ;;
    "" | [0-9-]* | *day* | *week* | *month* | *year* | *sun | *mon | *tue | *wed | *thu | *fri | *sat | next-* | last-* | tomorrow)
        new_todo "$@"
        ;;
    *)
        local has_m=false
        for a in "$@"; do
            [ "$a" = "-m" ] && has_m=true
        done
        if $has_m; then
            new_todo "$@"
        else
            find_or_create_note "$1"
        fi
        ;;
    esac
}

# Only run main if not in testing mode
if [[ "${BATS_TESTING:-}" != "true" ]]; then
    main "$@"
fi
