#!/usr/bin/env bash

#
# scan_alloc_null.sh
#
# Linux kernel allocation NULL-safety scanner.
#
# The scanner looks for allocation-like functions/macros containing
# "alloc", tracks the returned pointer, and looks for:
#
#   1. A NULL check:
#
#        if (p)
#        if (!p)
#        if (p == NULL)
#        if (p != NULL)
#        if (NULL == p)
#        if (NULL != p)
#        if (IS_ERR_OR_NULL(p))
#
#   2. A dereference before a NULL check:
#
#        p->member
#        p[index]
#        *p
#
# The second case is reported as a possible vulnerability.
#
# Usage:
#
#   ./scan_alloc_null.sh /path/to/linux
#
#   ./scan_alloc_null.sh -o report.txt /path/to/linux
#
#   ./scan_alloc_null.sh -l 50 -o report.txt /path/to/linux
#
#

set -u

LOOKAHEAD=50
LOG_FILE=""
KERNEL_DIR=""

usage()
{
    cat <<EOF
Usage:
    $0 [options] <linux-source-tree>

Options:
    -o FILE     Save report to FILE
    -l LINES    Maximum lines to track after allocation
                Default: 50
    -h          Show this help

Examples:

    $0 ~/src/linux

    $0 -o alloc-report.txt ~/src/linux

    $0 -l 100 -o alloc-report.txt ~/src/linux
EOF
}

#
# ------------------------------------------------------------
# Parse arguments
# ------------------------------------------------------------
#

while getopts ":o:l:h" opt; do
    case "$opt" in
        o)
            LOG_FILE="$OPTARG"
            ;;
        l)
            LOOKAHEAD="$OPTARG"
            ;;
        h)
            usage
            exit 0
            ;;
        \?)
            echo "ERROR: invalid option: -$OPTARG" >&2
            usage >&2
            exit 1
            ;;
        :)
            echo "ERROR: option -$OPTARG requires an argument" >&2
            exit 1
            ;;
    esac
done

shift $((OPTIND - 1))

if [[ $# -ne 1 ]]; then
    usage >&2
    exit 1
fi

KERNEL_DIR="$1"

if [[ ! -d "$KERNEL_DIR" ]]; then
    echo "ERROR: directory does not exist: $KERNEL_DIR" >&2
    exit 1
fi

if ! [[ "$LOOKAHEAD" =~ ^[0-9]+$ ]]; then
    echo "ERROR: lookahead must be a number" >&2
    exit 1
fi

#
# ------------------------------------------------------------
# Output
# ------------------------------------------------------------
#

if [[ -n "$LOG_FILE" ]]; then

    : > "$LOG_FILE" || {
        echo "ERROR: cannot create log file: $LOG_FILE" >&2
        exit 1
    }

    exec > >(tee "$LOG_FILE")
    exec 2>&1
fi

echo "============================================================"
echo " Linux Kernel Allocation NULL Checker"
echo "============================================================"
echo
echo "Source tree : $KERNEL_DIR"
echo "Lookahead   : $LOOKAHEAD lines"

if [[ -n "$LOG_FILE" ]]; then
    echo "Log file    : $LOG_FILE"
fi

echo

#
# ------------------------------------------------------------
# Allocation regex
# ------------------------------------------------------------
#
# Deliberately broad.
#
# This catches:
#
#   kmalloc
#   kzalloc
#   kcalloc
#   krealloc
#   kvmalloc
#   kvmalloc_array
#   vmalloc
#   vzalloc
#   kzalloc_objs
#   kmalloc_objs
#   devm_kzalloc
#   foo_alloc
#   foo_alloc_array
#
# etc.
#

ALLOC_RE='[A-Za-z_][A-Za-z0-9_]*alloc[A-Za-z0-9_]*'

TOTAL_FILES=0
TOTAL_ALLOCATIONS=0
TOTAL_CHECKED=0
TOTAL_WARNINGS=0

#
# Temporary file containing all source files.
#
FILE_LIST=$(mktemp)

trap 'rm -f "$FILE_LIST"' EXIT

#
# Use -print0 because kernel source paths can technically contain
# spaces or other special characters.
#
find "$KERNEL_DIR" \
    -type f \
    \( -name '*.c' -o -name '*.h' \) \
    -print0 > "$FILE_LIST"

TOTAL_FILES=$(tr -cd '\0' < "$FILE_LIST" | wc -c)

echo "C source files : $TOTAL_FILES"
echo
echo "Scanning..."
echo

#
# ------------------------------------------------------------
# Process every source file
# ------------------------------------------------------------
#

while IFS= read -r -d '' file; do

    #
    # Process one file.
    #
    result=$(
        awk \
            -v file="$file" \
            -v lookahead="$LOOKAHEAD" \
            -v alloc_re="$ALLOC_RE" '

        #
        # --------------------------------------------------------
        # Functions
        # --------------------------------------------------------
        #

        #
        # Return 1 when line contains a NULL check for var.
        #
        function is_null_check(line, var)
        {
            #
            # if (p)
            #
            if (line ~ "if[[:space:]]*\\([[:space:]]*" var "[[:space:]]*\\)") {
                return 1
            }

            #
            # if (likely(p))
            # if (unlikely(p))
            #
            if (line ~ "if[[:space:]]*\\([[:space:]]*(likely|unlikely)[[:space:]]*\\([[:space:]]*" var "[[:space:]]*\\)") {
                return 1
            }

            #
            # if (!p)
            #
            if (line ~ "![[:space:]]*" var "[[:space:]]*(\\)|&&|\\|\\||$)") {
                return 1
            }

            #
            # unlikely(!p)
            #
            if (line ~ "unlikely[[:space:]]*\\([[:space:]]*![[:space:]]*" var) {
                return 1
            }

            #
            # p == NULL
            #
            if (line ~ var "[[:space:]]*==[[:space:]]*NULL") {
                return 1
            }

            #
            # NULL == p
            #
            if (line ~ "NULL[[:space:]]*==[[:space:]]*" var) {
                return 1
            }

            #
            # p != NULL
            #
            if (line ~ var "[[:space:]]*!=[[:space:]]*NULL") {
                return 1
            }

            #
            # NULL != p
            #
            if (line ~ "NULL[[:space:]]*!=[[:space:]]*" var) {
                return 1
            }

            #
            # IS_ERR_OR_NULL(p)
            #
            if (line ~ "IS_ERR_OR_NULL[[:space:]]*\\([[:space:]]*" var "[[:space:]]*\\)") {
                return 1
            }

            #
            # IS_ERR(p)
            #
            if (line ~ "IS_ERR[[:space:]]*\\([[:space:]]*" var "[[:space:]]*\\)") {
                return 1
            }

            #
            # PTR_ERR_OR_ZERO(p)
            #
            if (line ~ "PTR_ERR_OR_ZERO[[:space:]]*\\([[:space:]]*" var "[[:space:]]*\\)") {
                return 1
            }

            return 0
        }


        #
        # Return 1 if var is actually dereferenced on this line.
        #
        function is_dereference(line, var, tmp)
        {
            #
            # ------------------------------------------------------------
            # p->member
            # ------------------------------------------------------------
            #
            if (line ~ var "[[:space:]]*->[[:space:]]*[A-Za-z_][A-Za-z0-9_]*")
                return 1

            #
            # ------------------------------------------------------------
            # p[index]
            # ------------------------------------------------------------
            #
            if (line ~ var "[[:space:]]*\\[")
                return 1

            #
            # ------------------------------------------------------------
            # *p
            #
            # Be careful here.
            #
            # This is NOT enough:
            #
            #     *p
            #
            # because it also matches:
            #
            #     struct foo *p;
            #
            #     void *p;
            #
            #     foo(struct bar *p);
            #
            # Therefore only consider *p when the line does NOT look like
            # a pointer declaration/prototype.
            # ------------------------------------------------------------
            #

            if (line ~ "\\*[[:space:]]*" var "([^A-Za-z0-9_]|$)") {

                tmp = line

                #
                # Remove everything after the variable. We only care about
                # what comes before *p.
                #
                sub("\\*[[:space:]]*" var ".*$", "", tmp)

                #
                # If this looks like a type declaration, it is not a
                # dereference.
                #
                if (tmp ~ "(^|[[:space:]])(struct|union|enum|void|char|short|int|long|signed|unsigned|const|volatile|static|extern|register|__[A-Za-z0-9_]+)[[:space:]]*$") {
                    return 0
                }

                #
                # Function parameter declaration:
                #
                #     foo(struct bar *p)
                #
                if (tmp ~ "(struct|union|enum|void|char|short|int|long|signed|unsigned|const|volatile)[^;=]*$") {
                    return 0
                }

                #
                # Otherwise consider it a real dereference.
                #
                return 1
            }

            return 0
        }

        #
        # Extract variable from the left side of:
        #
        #   p = kmalloc(...)
        #
        #   struct foo *p = kmalloc(...)
        #
        #   void *p = kzalloc(...)
        #
        function extract_variable(line,    lhs,n,parts,var)
        {
            lhs = line

            #
            # Everything before "=".
            #
            sub(/[[:space:]]*=.*/, "", lhs)

            #
            # Remove leading whitespace.
            #
            sub(/^[[:space:]]*/, "", lhs)

            #
            # Split by whitespace.
            #
            n = split(lhs, parts, /[[:space:]]+/)

            var = parts[n]

            #
            # Remove leading '*'.
            #
            gsub(/^[*]+/, "", var)

            #
            # Only simple identifiers.
            #
            if (var !~ /^[A-Za-z_][A-Za-z0-9_]*$/)
                return ""

            return var
        }


        #
        # --------------------------------------------------------
        # Main scanner
        # --------------------------------------------------------
        #

        BEGIN {
            pending_count = 0
            allocations = 0
            checked = 0
            warnings = 0
        }


        {
            current_line = $0

            #
            # ----------------------------------------------------
            # First process allocations we are already tracking.
            # ----------------------------------------------------
            #

            for (i = 1; i <= pending_count; i++) {

                if (pending_var[i] == "")
                    continue

                var = pending_var[i]

                #
                # A new assignment to the same variable means
                # the old allocation is no longer being tracked.
                #
                if (current_line ~ ("^[[:space:]]*" var "[[:space:]]*=")) {

                    pending_var[i] = ""
                    checked++

                    continue
                }

                #
                # ------------------------------------------------
                # NULL check
                # ------------------------------------------------
                #
                # This is checked BEFORE dereference detection.
                #
                # This is important for:
                #
                #   if (!p || !q)
                #
                # and:
                #
                #   if (p)
                #       p->foo = 1;
                #
                #

                if (is_null_check(current_line, var)) {

                    pending_var[i] = ""
                    checked++

                    continue
                }

                #
                # ------------------------------------------------
                # Dereference before NULL check
                # ------------------------------------------------
                #

                if (is_dereference(current_line, var)) {

                    warnings++

                    printf "\n"
                    printf "============================================================\n"
                    printf "WARNING: allocation dereferenced before NULL check\n"
                    printf "============================================================\n"
                    printf "File       : %s\n", file
                    printf "Allocation : line %d\n", pending_line[i]
                    printf "Variable   : %s\n", var
                    printf "\n"

                    printf "Allocation:\n"
                    printf "  %d: %s\n",
                           pending_line[i],
                           pending_text[i]

                    printf "\n"

                    printf "First dereference:\n"
                    printf "  %d: %s\n",
                           NR,
                           current_line

                    printf "\n"

                    printf "------------------------------------------------------------\n"

                    #
                    # Stop tracking this allocation.
                    #
                    pending_var[i] = ""

                    continue
                }

                #
                # Increment age.
                #
                pending_age[i]++

                #
                # If nothing interesting happens within lookahead,
                # stop tracking it.
                #
                # IMPORTANT:
                #
                # We DO NOT report this as a vulnerability.
                #
                if (pending_age[i] >= lookahead) {
                    pending_var[i] = ""
                }
            }


            #
            # ----------------------------------------------------
            # Find new allocation.
            # ----------------------------------------------------
            #

            #
            # Allocation must contain "=".
            #
            if (current_line !~ "=")
                next

            #
            # Find something containing "alloc".
            #
            if (current_line !~ ("(^|[^A-Za-z0-9_])" alloc_re "[[:space:]]*\\("))
                next

            #
            # Get RHS.
            #
            rhs = current_line

            sub(/^[^=]*=/, "", rhs)

            #
            # Remove whitespace.
            #
            sub(/^[[:space:]]*/, "", rhs)

            #
            # ----------------------------------------------------
            # Handle optional casts:
            #
            #   p = (struct foo *)kmalloc(...);
            #
            #   p = (void *) kzalloc(...);
            #
            # ----------------------------------------------------
            #

            while (rhs ~ "^\\([^()]*\\)[[:space:]]*") {
                sub("^\\([^()]*\\)[[:space:]]*", "", rhs)
            }

            #
            # The allocation function must now be first.
            #
            if (rhs !~ ("^" alloc_re "[[:space:]]*\\("))
                next

            #
            # Extract variable.
            #
            var = extract_variable(current_line)

            if (var == "")
                next

            #
            # Avoid duplicate tracking.
            #
            duplicate = 0

            for (i = 1; i <= pending_count; i++) {

                if (pending_var[i] == var) {
                    duplicate = 1
                    break
                }
            }

            if (duplicate)
                next

            #
            # Add pending allocation.
            #
            pending_count++

            pending_var[pending_count] = var
            pending_line[pending_count] = NR
            pending_text[pending_count] = current_line
            pending_age[pending_count] = 0

            allocations++
        }


        END {

            #
            # Anything still pending is simply unresolved.
            #
            # We deliberately DO NOT report it as a vulnerability.
            #
            printf "__ALLOC_STATS__ %d %d %d\n",
                   allocations,
                   checked,
                   warnings
        }

    ' "$file"
    )

    #
    # ------------------------------------------------------------
    # Read statistics.
    # ------------------------------------------------------------
    #

    stats=$(printf "%s\n" "$result" | tail -n 1)

    if [[ "$stats" == __ALLOC_STATS__* ]]; then

        read -r _ alloc checked warnings <<< "$stats"

        TOTAL_ALLOCATIONS=$((TOTAL_ALLOCATIONS + alloc))
        TOTAL_CHECKED=$((TOTAL_CHECKED + checked))
        TOTAL_WARNINGS=$((TOTAL_WARNINGS + warnings))

        #
        # Print everything except statistics.
        #
        printf "%s\n" "$result" | sed '$d'

    else

        #
        # Unexpected awk output.
        #
        printf "%s\n" "$result"

    fi

done < "$FILE_LIST"


#
# ------------------------------------------------------------
# Summary
# ------------------------------------------------------------
#

echo
echo "============================================================"
echo " Summary"
echo "============================================================"
echo
echo "Files scanned      : $TOTAL_FILES"
echo "Allocations found  : $TOTAL_ALLOCATIONS"
echo "NULL checks found  : $TOTAL_CHECKED"
echo "Possible problems  : $TOTAL_WARNINGS"
echo

if [[ "$TOTAL_WARNINGS" -eq 0 ]]; then

    echo "No possible unchecked allocation dereferences found."

else

    echo "WARNING: $TOTAL_WARNINGS possible unchecked allocation dereference(s) found."

fi

echo

if [[ -n "$LOG_FILE" ]]; then
    echo "Report saved to: $LOG_FILE"
fi
