Search these bases in order:

1. A directory conventionally used for reviews (`reviews/` or similar).
2. An existing scratch directory at the repository root (`tmp/`, `temp/`, `scratch/`, or similar).
3. The repository root, or the current working directory if not in a repository.

In each base, look for review directories in `<base>/reviews/`. When the base is itself the reviews
directory, look directly in the base. A review directory is a folder named `<NN>-<label>` that
holds `report.md`. This command prints the report of the highest-numbered review directory in a
folder, or nothing:

```sh
(cd <folder> && ls [0-9]*-*/report.md 2>/dev/null | sort -n | tail -n 1)
```

Use the first base that holds a review directory, and the highest-numbered directory in that base.
Confirm the directory with the user before you continue.
