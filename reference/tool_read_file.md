# Read file contents

A tool that reads a text file, or part of one, and returns its lines
with their numbers. It also reads the text of a PDF, which needs the
pdftools package (or the Python module pypdf through reticulate).

One call returns up to 2,000 lines or 32 KB, whichever comes first. When
that isn't the whole file, a note at the end says how many lines the
file has and which line to read on from. Lines over 2,000 characters are
cut.

## Usage

``` r
tool_read_file(path, start_line = NULL, max_lines = NULL, pages = NULL)
```

## Format

A tool definition created with
[`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html).

## Arguments

- path:

  Path to the file to read.

- start_line:

  First line to read, counting from 1. Text files only.

- max_lines:

  Number of lines to read, at most 2,000. Text files only.

- pages:

  Optional PDF page selection, such as `"1,3-5"`. PDF files only.

## Value

One string. Each line of a text file is its number, a tab and the line.
Each page of a PDF follows a line such as `--- page 3 of 12 ---`.

## Details

Text that isn't valid UTF-8 is read as Latin-1, and the result says so.
A file with NUL bytes near its start is refused as not text.

## Examples

``` r
path <- tempfile(fileext = ".txt")
writeLines(letters, path)
cat(tool_read_file(path, start_line = 10, max_lines = 3))
#> 10   j
#> 11   k
#> 12   l
#> [Lines 10-12 of 26. To read on, set start_line to 13.]
unlink(path)
```
