# What the file tools show the model when a file or a listing is long, or
# isn't plain UTF-8 text.

write_bytes <- function(..., env = parent.frame()) {
  path <- withr::local_tempfile(fileext = ".txt", .local_envir = env)
  writeBin(
    unlist(lapply(list(...), function(x) {
      if (is.character(x)) charToRaw(x) else as.raw(x)
    })),
    path
  )
  path
}

test_that("read_file reads part of a file and says where to read on", {
  path <- withr::local_tempfile()
  writeLines(sprintf("line %d", 1:5000), path)

  expect_identical(
    tool_read_file(path, start_line = 2400, max_lines = 2),
    paste(
      "2400\tline 2400",
      "2401\tline 2401",
      "[Lines 2400-2401 of 5000. To read on, set start_line to 2402.]",
      sep = "\n"
    )
  )
  expect_identical(
    tool_read_file(path, start_line = 5000),
    "5000\tline 5000\n[Lines 5000-5000 of 5000, the end of the file.]"
  )
  # A file longer than one block of reading.
  long <- withr::local_tempfile()
  writeLines(as.character(1:25000), long)
  expect_match(
    tool_read_file(long, start_line = 20001, max_lines = 1),
    "20001\t20001\n[Lines 20001-20001 of 25000.",
    fixed = TRUE
  )
})

test_that("read_file calls that follow its notes cover the whole file", {
  path <- withr::local_tempfile()
  lines <- sprintf("%d %s", 1:3000, strrep("x", (1:3000) %% 60))
  writeLines(lines, path)

  seen <- character()
  start <- 1
  repeat {
    result <- tool_read_file(path, start_line = start)
    # Small enough that the default ContextPolicy leaves it in the context.
    expect_lt(nchar(result, "bytes"), 33000)
    shown <- strsplit(result, "\n", fixed = TRUE)[[1]]
    seen <- c(
      seen,
      sub("^[0-9]+\t", "", grep("^[0-9]+\t", shown, value = TRUE))
    )
    nxt <- regmatches(result, regexec("set start_line to ([0-9]+)", result))
    if (!length(nxt[[1]])) {
      break
    }
    start <- as.integer(nxt[[1]][[2]])
  }

  expect_identical(seen, lines)
})

test_that("read_file never returns more than 2000 lines", {
  path <- withr::local_tempfile()
  writeLines(rep("x", 3000), path)

  expect_match(
    tool_read_file(path, max_lines = 3000),
    "[Lines 1-2000 of 3000.",
    fixed = TRUE
  )
})

test_that("read_file handles line endings, empty files and long lines", {
  expect_identical(
    tool_read_file(write_bytes("a\r\nb\r\n")),
    "1\ta\n2\tb"
  )
  expect_identical(tool_read_file(write_bytes("a\nb")), "1\ta\n2\tb")
  expect_identical(tool_read_file(write_bytes("a\n\n")), "1\ta\n2\t")
  expect_identical(tool_read_file(write_bytes("")), "[The file is empty.]")

  minified <- tool_read_file(write_bytes(strrep("x", 50000), "\nlast\n"))
  expect_identical(
    minified,
    paste0(
      "1\t",
      strrep("x", 2000),
      " [... 48000 more characters in this line]\n2\tlast"
    )
  )
})

test_that("read_file returns valid UTF-8 whatever the file holds", {
  utf8 <- write_bytes(c(0xef, 0xbb, 0xbf), "caf\u00e9\n")
  expect_identical(tool_read_file(utf8), "1\tcaf\u00e9")

  latin1 <- write_bytes("ok\ncaf", 0xe9, "\n")
  result <- tool_read_file(latin1)
  expect_true(validUTF8(result))
  expect_match(result, "2\tcaf\u00e9\n[The file is not UTF-8", fixed = TRUE)

  expect_error(
    tool_read_file(write_bytes("PK", c(3, 4, 0, 0), "x\n")),
    "not a text file",
    class = "ellmer_tool_reject"
  )
})

test_that("read_file explains a request it can't answer", {
  path <- write_bytes("a\nb\n")
  expect_error(
    tool_read_file(path, start_line = 9),
    "start_line` is 9, but the file has 2 lines",
    class = "ellmer_tool_reject"
  )
  expect_error(
    tool_read_file(path, max_lines = 0),
    "positive whole number",
    class = "ellmer_tool_reject"
  )
  expect_error(
    tool_read_file(tempdir()),
    "This is a directory",
    class = "ellmer_tool_reject"
  )
})

test_that("an edit copied with read_file's line numbers says what is wrong", {
  path <- write_bytes("alpha\nbeta\n")
  copied <- tool_read_file(path)

  expect_error(
    tool_edit_file(path, copied, "gamma"),
    "Leave out the line numbers",
    class = "ellmer_tool_reject"
  )
  expect_error(
    tool_multi_edit(path, list(list(old_text = "2\tbeta", new_text = "x"))),
    "Leave out the line numbers",
    class = "ellmer_tool_reject"
  )
  missing <- expect_error(tool_edit_file(path, "delta", "x"), "was not found")
  expect_no_match(conditionMessage(missing), "line numbers")

  tool_edit_file(path, gsub("(?m)^[0-9]+\t", "", copied, perl = TRUE), "gamma")
  expect_identical(readLines(path), "gamma")
})

test_that("list_files and glob_files say what they left out", {
  directory <- withr::local_tempdir()
  file.create(file.path(directory, sprintf("sample_%04d.csv", 1:620)))

  listing <- strsplit(tool_list_files(directory), "\n")[[1]]
  expect_identical(listing[[2]], "Files: 620 (first 500 shown)")
  expect_length(grep("sample_", listing), 500)
  expect_match(listing[[length(listing)]], "[120 more not shown.", fixed = TRUE)

  found <- strsplit(tool_glob_files("*.csv", directory), "\n")[[1]]
  expect_identical(found[[2]], "Matches: 620 (first 500 shown)")
  expect_match(found[[length(found)]], "[120 more not shown.", fixed = TRUE)

  # Following the advice gives a complete listing.
  narrowed <- tool_list_files(directory, pattern = "_000")
  expect_match(narrowed, "Files: 9\n", fixed = TRUE)
  expect_no_match(narrowed, "not shown")
})

test_that("** in a glob matches any number of directories, including none", {
  root <- withr::local_tempdir()
  dir.create(file.path(root, "src", "deep", "er"), recursive = TRUE)
  files <- c("a.R", "src/b.R", "src/deep/er/c.R", "src/xb.R", "src/d.py")
  file.create(file.path(root, files))
  found <- function(pattern) {
    lines <- strsplit(tool_glob_files(pattern, root), "\n")[[1]]
    intersect(lines, files)
  }

  expect_setequal(found("**/*.R"), files[1:4])
  expect_setequal(found("src/**/*.R"), files[2:4])
  expect_setequal(found("src/**/**/b.R"), "src/b.R")
  expect_setequal(found("**/b.R"), "src/b.R")
  expect_setequal(found("src/**"), files[2:5])
  expect_setequal(found("*.R"), files[1:4])
  expect_setequal(found("src/*.R"), files[c(2, 4)])
})

test_that("a search leaves out .git unless it is named", {
  root <- withr::local_tempdir()
  dir.create(file.path(root, "sub", ".git", "hooks"), recursive = TRUE)
  dir.create(file.path(root, ".github"))
  hidden <- file.path(root, "sub", ".git", "config")
  writeLines("url = https://token@example.com", hidden)
  writeLines("url = docs", file.path(root, ".github", "notes.txt"))
  writeLines("url = ignored", file.path(root, ".gitignore"))

  expect_identical(
    strsplit(tool_glob_files("**", root), "\n")[[1]][-(1:3)],
    c(".github", ".github/notes.txt", ".gitignore", "sub")
  )
  expect_match(tool_glob_files("sub/.git/*", root), "sub/.git/config")

  matches <- tool_grep_files("url", root)
  expect_no_match(matches, "token")
  expect_match(matches, ".github/notes.txt:1", fixed = TRUE)
  expect_match(matches, ".gitignore:1", fixed = TRUE)
  expect_match(tool_grep_files("url", dirname(hidden)), "token")
})

test_that("write_file ends a file with one newline", {
  path <- withr::local_tempfile()
  written <- function(content) {
    tool_write_file(path, content)
    readChar(path, 100L)
  }
  expect_identical(written("a\nb"), "a\nb\n")
  expect_identical(written("a\nb\n"), "a\nb\n")
  expect_identical(written("a\n\n"), "a\n\n")
})

test_that("write_file saves the text it was sent on every system", {
  path <- withr::local_tempfile()
  bytes <- function() readBin(path, "raw", 100L)

  tool_write_file(path, "a\r\nb\r\n")
  expect_identical(bytes(), charToRaw("a\r\nb\r\n"))

  tool_write_file(path, "caf\u00e9\n")
  tool_write_file(path, "b\nc", append = TRUE)
  expect_identical(bytes(), charToRaw("caf\u00e9\nb\nc"))
})

test_that("write_file never runs its path as a command", {
  skip_on_os("windows")
  withr::local_dir(withr::local_tempdir())

  tool_write_file("|cat > ran", "text", append = TRUE)
  expect_identical(list.files(), "|cat > ran")
})

test_that("a listing of long paths stays within one result", {
  directory <- withr::local_tempdir()
  file.create(file.path(directory, paste0(1:300, "_", strrep("n", 200))))

  listing <- tool_list_files(directory)

  expect_lt(nchar(listing, "bytes"), 34000)
  expect_match(listing, "more not shown")
})

test_that("grep_files says when there are more matches", {
  directory <- withr::local_tempdir()
  writeLines(sprintf("hit %d", 1:5), file.path(directory, "a.txt"))

  cut <- tool_grep_files("hit", directory, max_matches = 4)
  expect_match(cut, "a.txt:4: hit 4\n[Stopped after 4 matches;", fixed = TRUE)
  expect_match(cut, "raise max_matches", fixed = TRUE)
  expect_no_match(cut, "hit 5", fixed = TRUE)

  # Exactly as many as asked for is a complete answer.
  expect_no_match(
    tool_grep_files("hit", directory, max_matches = 5),
    "Stopped"
  )

  writeLines(
    rep(paste("hit", strrep("x", 400)), 300),
    file.path(directory, "b")
  )
  full <- tool_grep_files("hit", directory, max_matches = 1000)
  expect_lt(nchar(full, "bytes"), 34000)
  expect_match(full, "there are more. Narrow pattern or path.]", fixed = TRUE)
})

test_that("grep_files searches one file and shows the match in a long line", {
  directory <- withr::local_tempdir()
  path <- file.path(directory, "min.js")
  writeLines(paste0(strrep("a", 5000), "needle", strrep("b", 5000)), path)
  writeLines("needle", file.path(directory, "other.txt"))

  result <- tool_grep_files("needle", path)

  expect_match(result, "min.js:1: \\[\\.\\.\\.\\] a+needleb+ \\[\\.\\.\\.\\]$")
  expect_lt(nchar(result), 700)
  expect_no_match(result, "other.txt", fixed = TRUE)
})

test_that("grep_files searches text in other encodings and skips binary files", {
  directory <- withr::local_tempdir()
  writeBin(
    c(charToRaw("caf"), as.raw(0xe9), charToRaw(" needle\n")),
    file.path(directory, "latin1.txt")
  )
  writeBin(
    c(as.raw(0:3), charToRaw("needle\n")),
    file.path(directory, "data.bin")
  )

  expect_no_warning(result <- tool_grep_files("needle", directory))

  expect_match(result, "latin1.txt:1: caf\u00e9 needle", fixed = TRUE)
  expect_match(result, "Matches: 1\n", fixed = TRUE)
})

test_that("read_csv shows as many rows as the model asks for", {
  path <- withr::local_tempfile(fileext = ".csv")
  utils::write.csv(
    data.frame(id = sprintf("row-%02d", 1:60)),
    path,
    row.names = FALSE
  )

  result <- tool_read_csv(path, show_head = 30)

  expect_match(result, "First 30 rows:", fixed = TRUE)
  expect_match(result, "row-30", fixed = TRUE)
  expect_no_match(result, "row-31", fixed = TRUE)
})
