# `convert_simple_pm_ops`

Convert Linux kernel drivers from the deprecated `SIMPLE_DEV_PM_OPS()` API to the newer `DEFINE_SIMPLE_DEV_PM_OPS()` API.

## What it does

For each C source/header file under the specified directory, the tool:

1. Replaces:

   ```c
   SIMPLE_DEV_PM_OPS(...)
   ```

   with:

   ```c
   DEFINE_SIMPLE_DEV_PM_OPS(...)
   ```

2. Removes `__maybe_unused` from the suspend/resume callbacks associated with the converted PM ops.

3. Converts the corresponding driver PM pointer:

   ```c
   .pm = &foo_pm_ops,
   ```

   to:

   ```c
   .pm = pm_sleep_ptr(&foo_pm_ops),
   ```

The `.pm` conversion is limited to PM-op structures that were identified from `SIMPLE_DEV_PM_OPS()`. The tool does not blindly convert every `.pm = &...` occurrence.

## Requirements

* Python 3
* A Linux kernel source tree

No third-party Python packages are required.

## Usage

Run the tool against a directory:

```bash
python3 convert_simple_pm_ops.py drivers/
```

For example, to process only the memory drivers:

```bash
python3 convert_simple_pm_ops.py drivers/memory/
```

## Dry run

Before modifying anything, use `--dry-run`:

```bash
python3 convert_simple_pm_ops.py drivers/ --dry-run
```

This reports files that would be modified without changing them.

It is recommended to always perform a dry run before applying a large conversion.

## Example

### Before

```c
static int __maybe_unused pl353_smc_suspend(struct device *dev)
{
	...
}

static int __maybe_unused pl353_smc_resume(struct device *dev)
{
	...
}

static SIMPLE_DEV_PM_OPS(pl353_smc_dev_pm_ops, pl353_smc_suspend,
			 pl353_smc_resume);

static struct amba_driver pl353_smc_driver = {
	.drv = {
		.name = "pl353-smc",
		.pm = &pl353_smc_dev_pm_ops,
	},
};
```

### After

```c
static int pl353_smc_suspend(struct device *dev)
{
	...
}

static int pl353_smc_resume(struct device *dev)
{
	...
}

static DEFINE_SIMPLE_DEV_PM_OPS(pl353_smc_dev_pm_ops, pl353_smc_suspend,
				pl353_smc_resume);

static struct amba_driver pl353_smc_driver = {
	.drv = {
		.name = "pl353-smc",
		.pm = pm_sleep_ptr(&pl353_smc_dev_pm_ops),
	},
};
```

## Recommended workflow

Run the conversion on a clean git working tree:

```bash
git status
```

Then perform a dry run:

```bash
python3 convert_simple_pm_ops.py drivers/ --dry-run
```

Apply the conversion:

```bash
python3 convert_simple_pm_ops.py drivers/
```

Review the resulting changes:

```bash
git diff
```

Check for whitespace errors:

```bash
git diff --check
```

Then build/test the affected kernel configuration.

## Limitations

This is a source transformation script rather than a full C parser. It is intended for the relatively regular syntax used by Linux kernel drivers.

In particular, review the resulting diff for:

* Unusual formatting of `SIMPLE_DEV_PM_OPS()`
* Macros that construct PM operations indirectly
* Non-standard declarations of suspend/resume callbacks
* Drivers with additional runtime PM operations
* Generated or vendor source files

Do not assume that every driver using PM operations should use `pm_sleep_ptr()`. This tool specifically applies `pm_sleep_ptr()` to PM-op structures that were defined using `SIMPLE_DEV_PM_OPS()`.

## License

The tool is intended for use with the Linux kernel source tree. Choose an appropriate license for the script if it is submitted or distributed independently.
