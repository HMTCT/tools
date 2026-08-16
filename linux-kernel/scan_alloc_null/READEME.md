Sure. I'll give you the raw README.md source as a single plain-text code block, with no extra formatting around it.

# Linux Kernel Allocation NULL Checker

A lightweight Bash/awk static-analysis tool for scanning the Linux kernel
source tree for possible NULL-pointer dereferences following memory
allocation.

The goal is to find code patterns where an allocation result is used before
the code has established that the allocation succeeded.

> NOTE: This is a heuristic scanner, not a complete C static analyzer.
> Reported results must be manually reviewed.

---

## Features

- Scans Linux kernel `.c` and `.h` files.
- Detects allocation-like functions/macros containing `alloc`.
- Supports kernel-specific helpers such as:
  - `kmalloc()`
  - `kzalloc()`
  - `kcalloc()`
  - `krealloc()`
  - `kvmalloc()`
  - `kvmalloc_array()`
  - `kzalloc_objs()`
  - `devm_kzalloc()`
  - custom `*_alloc*()` helpers
- Detects common NULL checks.
- Handles compound NULL checks.
- Detects common pointer dereferences:
  - `ptr->member`
  - `ptr[index]`
- Avoids treating pointer declarations as dereferences.
- Reports the first detected dereference before a NULL check.
- Supports configurable lookahead.
- Can save the complete report to a file.
- Processes files individually to avoid loading the whole kernel tree into
  memory.

---

## What It Detects

The allocation matching rule is intentionally broad:

    [A-Za-z_][A-Za-z0-9_]*alloc[A-Za-z0-9_]*

This allows the scanner to detect allocation helpers without maintaining
a manually updated list.

For example:

    kmalloc(...)
    kzalloc(...)
    kcalloc(...)
    krealloc(...)
    kvmalloc(...)
    kvmalloc_array(...)
    vmalloc(...)
    vzalloc(...)
    kzalloc_objs(...)
    devm_kzalloc(...)
    foo_alloc(...)
    foo_alloc_array(...)
    my_custom_allocator(...)

### Example

This code is suspicious:

    struct foo *foo = kzalloc(sizeof(*foo), GFP_KERNEL);

    foo->value = 123;

The scanner reports this because the allocation result is used through
`foo->value` before an obvious NULL check.

---

## NULL Check Detection

The scanner recognizes several common NULL-check patterns.

### `if (!ptr)`

    ptr = kmalloc(size, GFP_KERNEL);

    if (!ptr)
            return -ENOMEM;

    ptr->value = 1;

This is considered safe.

### `if (ptr)`

    ptr = kzalloc(size, GFP_KERNEL);

    if (ptr) {
            ptr->value = 1;
    }

This is considered safe.

### `ptr == NULL`

    if (ptr == NULL)
            return -ENOMEM;

This is recognized.

### `ptr != NULL`

    if (ptr != NULL)
            use(ptr);

This is recognized.

### `NULL == ptr`

    if (NULL == ptr)
            return -ENOMEM;

This is recognized.

### `NULL != ptr`

    if (NULL != ptr)
            use(ptr);

This is recognized.

### `unlikely(!ptr)`

    if (unlikely(!ptr))
            return -ENOMEM;

This is recognized.

### `IS_ERR_OR_NULL()`

    if (IS_ERR_OR_NULL(ptr))
            return -EINVAL;

This is recognized.

### `IS_ERR()`

    if (IS_ERR(ptr))
            return PTR_ERR(ptr);

This is recognized.

### `PTR_ERR_OR_ZERO()`

    ret = PTR_ERR_OR_ZERO(ptr);

This is recognized as handling the pointer.

---

## Compound NULL Checks

The scanner supports compound conditions.

For example:

    keys = kvmalloc_array(max_count, key_size,
                          GFP_USER | __GFP_NOWARN);

    values = kvmalloc_array(max_count, value_size,
                            GFP_USER | __GFP_NOWARN);

    cursor = kmalloc(key_size,
                     GFP_USER | __GFP_NOWARN);

    if (!keys || !values || !cursor) {
            ret = -ENOMEM;
            goto free;
    }

The scanner recognizes that:

    keys
    values
    cursor

are all checked.

Another example:

    keys = kvmalloc_array(max_count, key_size,
                          GFP_USER | __GFP_NOWARN);

    values = kvmalloc_array(max_count, value_size,
                            GFP_USER | __GFP_NOWARN);

    if (do_delete)
            del_elems = kvmalloc_array(max_count,
                                       sizeof(void *),
                                       GFP_USER | __GFP_NOWARN);

    cursor = kmalloc(key_size, GFP_USER | __GFP_NOWARN);

    if (!keys || !values || !cursor ||
        (do_delete && !del_elems)) {
            ret = -ENOMEM;
            goto free;
    }

The scanner recognizes the checks for:

    keys
    values
    cursor
    del_elems

and does not report these allocations as unchecked.

---

## Dereference Detection

The scanner currently focuses on two reliable forms of pointer dereference.

### Structure member access

    ptr->member

Example:

    cb = kzalloc(size, GFP_ATOMIC);

    cb->data = data;

This is reported because `cb` is dereferenced before an obvious NULL
check.

### Array indexing

    ptr[index]

Example:

    imx_uart_clocks = kzalloc_objs(struct clk *, num);

    for (i = 0; i < num; i++) {
            imx_uart_clocks[i] = of_clk_get(of_stdout, i);
    }

This is reported because `imx_uart_clocks[i]` is reached without an
obvious NULL check.

---

## False Positive Avoidance

The scanner does not simply search for:

    *p

because that produces many false positives in C source code.

For example:

    struct sk_buff *skb = kzalloc(...);

contains `*skb` as part of a pointer declaration, but this is NOT a
dereference.

Likewise:

    void napi_consume_skb(struct sk_buff *skb, int budget);

contains a pointer parameter declaration and must not be interpreted as
`skb` being dereferenced.

For this reason, the scanner currently focuses primarily on:

    ptr->member

and:

    ptr[index]

These provide a much better signal for a lightweight regex-based scanner.

---

## What Is Considered a Problem?

The scanner follows this basic model:

                    allocation
                        |
                        v
                 +-------------+
                 | Track ptr   |
                 +-------------+
                        |
              +---------+---------+
              |                   |
              v                   v
         NULL check          dereference
              |                   |
              v                   v
            SAFE               WARNING

For example:

    ptr = kzalloc(...);

    if (!ptr)
            return -ENOMEM;

    ptr->foo = 1;

is safe.

But:

    ptr = kzalloc(...);

    ptr->foo = 1;

is reported.

---

## What Is NOT Considered a Problem?

An allocation without an immediately visible NULL check is not
automatically reported.

For example:

    ptr = kzalloc(...);

    foo();
    bar();
    baz();

is not automatically considered a vulnerability.

The scanner only reports the allocation when it sees a relevant
dereference before a recognized NULL check.

This significantly reduces false positives.

---

## Installation

No external dependencies are required beyond standard Unix tools.

The script requires:

- Bash
- `awk`
- `find`
- `sed`
- `mktemp`
- `wc`
- `tee`
- `tr`

Make the scanner executable:

    chmod +x scan_alloc_null.sh

---

## Usage

### Scan the Linux kernel

    ./scan_alloc_null.sh /path/to/linux

Example:

    ./scan_alloc_null.sh ~/src/linux

### Save the report

Use `-o`:

    ./scan_alloc_null.sh -o alloc-report.txt ~/src/linux

The output is displayed on the terminal and simultaneously written to:

    alloc-report.txt

### Change the lookahead

The default lookahead is 50 source lines.

Use `-l` to change it:

    ./scan_alloc_null.sh -l 100 ~/src/linux

For example:

    ./scan_alloc_null.sh -l 100 -o alloc-report.txt ~/src/linux

A larger value allows the scanner to track an allocation for more lines.

---

## Command-Line Options

    Usage:
        ./scan_alloc_null.sh [options] <linux-source-tree>

    Options:
        -o FILE     Save report to FILE
        -l LINES    Maximum lines to track after allocation
                    Default: 50
        -h          Show help

Examples:

    ./scan_alloc_null.sh ~/linux

    ./scan_alloc_null.sh -o report.txt ~/linux

    ./scan_alloc_null.sh -l 100 ~/linux

    ./scan_alloc_null.sh -l 100 -o report.txt ~/linux

---

## Example Warning

Given:

    ptr = kzalloc(sizeof(*ptr), GFP_KERNEL);

    ptr->value = 10;

the scanner can produce:

    ============================================================
    WARNING: allocation dereferenced before NULL check
    ============================================================
    File       : ./drivers/example/foo.c
    Allocation : line 123
    Variable   : ptr

    Allocation:
      123: ptr = kzalloc(sizeof(*ptr), GFP_KERNEL);

    First dereference:
      125: ptr->value = 10;

    ------------------------------------------------------------

---

## Example: Safe Code

This should not generate a warning:

    ptr = kzalloc(sizeof(*ptr), GFP_KERNEL);

    if (!ptr)
            return -ENOMEM;

    ptr->value = 10;

Likewise:

    ptr = kzalloc(sizeof(*ptr), GFP_KERNEL);

    if (ptr)
            ptr->value = 10;

is considered safe.

---

## Example: `kzalloc_objs()`

The scanner intentionally supports allocation helpers that are not part
of a fixed list.

For example:

    imx_uart_clocks = kzalloc_objs(struct clk *, num);

    for (i = 0; i < num; i++)
            imx_uart_clocks[i] = of_clk_get(of_stdout, i);

`kzalloc_objs()` contains `alloc`, so it is detected automatically.

The subsequent:

    imx_uart_clocks[i]

is detected as a dereference.

The scanner therefore reports a possible problem.

---

## Example: `kvmalloc_array()`

This is also detected:

    keys = kvmalloc_array(max_count, key_size,
                          GFP_USER | __GFP_NOWARN);

    values = kvmalloc_array(max_count, value_size,
                            GFP_USER | __GFP_NOWARN);

    cursor = kmalloc(key_size, GFP_USER | __GFP_NOWARN);

    if (!keys || !values || !cursor) {
            ret = -ENOMEM;
            goto free;
    }

No warning should be generated for these allocations because the
scanner finds:

    !keys
    !values
    !cursor

---

## Scanning Only a Subsystem

You do not have to scan the entire kernel.

For example:

    ./scan_alloc_null.sh drivers/clk/

or:

    ./scan_alloc_null.sh drivers/net/

You can also scan a specific directory:

    ./scan_alloc_null.sh fs/

This is useful during development when you only care about one subsystem.

---

## Recommended Workflow

A typical scan can be performed with:

    ./scan_alloc_null.sh -o alloc-report.txt ~/src/linux

Then inspect the report:

    less alloc-report.txt

Or search only warnings:

    grep -n "WARNING:" alloc-report.txt

---

## How to Review a Warning

A warning does not automatically mean that the Linux kernel contains
a vulnerability.

For each result, check:

1. Can the allocation actually return `NULL`?
2. Is there a NULL check outside the scanner's lookahead window?
3. Is the pointer checked by another helper?
4. Is the pointer guaranteed to be valid by surrounding logic?
5. Is the allocation result passed to another function that performs
   the check?
6. Is the dereference reachable when the allocation fails?
7. Is the allocation intentionally allowed to return `NULL`?
8. Does the code use an error-pointer convention instead of NULL?

For example:

    ptr = kzalloc(...);
    foo(ptr);

may be completely safe if `foo()` handles a NULL pointer correctly.

A simple `awk` scanner cannot reliably determine this.

---

## Limitations

This tool is a heuristic source-code scanner.

It is NOT a complete C parser, compiler, or semantic static analyzer.

It does not fully understand:

- C control flow
- C scopes
- function boundaries
- macros
- inline functions
- aliases
- pointer ownership
- interprocedural data flow
- interprocedural NULL checks
- helper functions
- complex expressions
- conditional compilation
- generated source
- compiler transformations
- allocation wrappers whose names do not contain `alloc`

For example:

    ptr = my_allocator(...);

    if (check_pointer(ptr))
            use(ptr);

may not be recognized as a NULL check.

Likewise:

    ptr = kzalloc(...);
    foo(ptr);

may be completely safe if `foo()` handles NULL.

---

## Important Limitation: Control Flow

The current implementation primarily uses source-code order.

Consider:

    ptr = kzalloc(...);

    if (error)
            goto out;

    if (!ptr)
            return -ENOMEM;

    ptr->value = 1;

A real static analyzer understands the control flow.

A simple `awk` scanner does not.

Similarly:

    ptr = kzalloc(...);

    if (condition)
            ptr->value = 1;

    if (!ptr)
            return -ENOMEM;

The dereference occurs before the NULL check and should be considered
suspicious.

The scanner is intentionally conservative about this.

---

## Important Limitation: Function Boundaries

The current implementation does not implement a full C parser.

This means complex cases involving separate functions, macros, nested
scopes, or unusual formatting may produce false positives or false
negatives.

For example:

    struct foo *p = kzalloc(...);

    ...

    some_other_function(p);

A semantic analyzer can understand the relationship between the
allocation and the function call.

This script cannot reliably determine what happens inside
`some_other_function()`.

---

## Allocation Matching

The allocation detection uses:

    [A-Za-z_][A-Za-z0-9_]*alloc[A-Za-z0-9_]*

The intention is to catch new or subsystem-specific allocation helpers
automatically.

This is preferable to maintaining a list such as:

    kmalloc
    kzalloc
    kcalloc
    kvmalloc
    ...

because Linux kernel code contains many allocation wrappers.

However, this broad matching can also produce false positives for
functions whose names contain `alloc` but whose semantics are not
equivalent to a memory allocation.

Therefore allocation matches should also be reviewed.

---

## Performance

The scanner processes source files one at a time.

It does not load the entire kernel source tree into memory.

For a large Linux kernel tree, the scan can still take some time because
every `.c` and `.h` file is examined.

For faster testing, scan a subsystem first:

    ./scan_alloc_null.sh drivers/net/

Then perform a complete scan:

    ./scan_alloc_null.sh -o full-report.txt ~/src/linux

---

## Output Summary

At the end of the scan, the tool prints a summary similar to:

    ============================================================
     Summary
    ============================================================

    Files scanned      : 32456
    Allocations found  : 182734
    NULL checks found  : 161202
    Possible problems  : 37

    WARNING: 37 possible unchecked allocation dereference(s) found.

The numbers are intended to provide an overview of the scan.

They should not be interpreted as proof of the number of vulnerabilities.

---

## Exit Status

The scanner is primarily intended for auditing and currently does not
use the warning count as a security verdict.

A non-zero warning count means that suspicious patterns were found, not
that vulnerabilities have been confirmed.

---

## Future Improvements

Potential future improvements include:

- Proper C function-boundary detection.
- Scope-aware tracking.
- Better handling of nested `{}` blocks.
- Better multi-line expression handling.
- Better macro handling.
- Better `goto` error-path analysis.
- Recognition of more error-pointer patterns.
- Recognition of helper functions that perform NULL checks.
- More accurate pointer dereference detection.
- Tracking pointer aliases.
- Basic control-flow analysis.
- JSON output.
- CSV output.
- SARIF output.
- Integration with CI systems.
- Integration with Linux kernel static-analysis workflows.
- Coccinelle-based semantic checking.
- Clang AST-based analysis.

---

## Why Use This Tool?

Tools such as full static analyzers are much more powerful, but they can
also be more complicated to configure and run.

This script is intended to provide a quick first-pass scan of a Linux
kernel tree.

It is particularly useful when:

- Auditing a new driver.
- Reviewing a kernel subsystem.
- Looking for recently introduced allocation bugs.
- Checking vendor kernel trees.
- Performing an initial security audit.
- Searching for suspicious allocation/dereference patterns.
- Running a quick scan before a deeper manual review.

The scanner trades semantic accuracy for simplicity and speed of
development.

---

## Disclaimer

This tool is intended as a source-code auditing aid.

A warning means:

> This code contains a pattern that may represent an unchecked allocation.

It does NOT mean that the code definitely contains a vulnerability.

Likewise, the absence of a warning does not prove that the allocation
is safe.

Always manually review reported results.

For security-sensitive analysis, use this scanner as one part of a larger
review process together with proper static-analysis tools, compiler
diagnostics, semantic analysis, and manual code review.

---