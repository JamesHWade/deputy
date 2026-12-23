skip_if_not_installed("xml2")

test_that("display HTML keeps structure and drops active content", {
  html <- paste0(
    "<div class=\"measure\" onclick=\"steal()\" data-row=\"1\">",
    "<script>steal()</script><strong>60</strong>",
    "<img src=\"data:image/png;base64,iVBORw0KGgo=\" alt=\"plot\" onerror=\"x()\">",
    "<img src=\"javascript:alert(1)\">",
    "<img src=\"https://t.example/p.gif\">",
    "<a href=\"javascript:alert(1)\">bad</a>",
    "<a href=\"https://example.org/doc\">doc</a>",
    "<iframe src=\"https://example.org\"></iframe>",
    "<form action=\"/x\"><input name=\"y\"></form>",
    "<span style=\"color:red;position:fixed;background:url(https://t.example/p.gif)\">r</span>",
    "</div>"
  )
  safe <- subagent_display_html(html)
  expect_identical(
    safe,
    paste0(
      "<div class=\"measure\"><strong>60</strong>",
      "<img src=\"data:image/png;base64,iVBORw0KGgo=\" alt=\"plot\"/>",
      "<img/><img/><a>bad</a>",
      "<a href=\"https://example.org/doc\" target=\"_blank\" ",
      "rel=\"noopener noreferrer\">doc</a>",
      "<span style=\"color:red\">r</span></div>"
    )
  )
})

test_that("inline SVG icons keep their geometry", {
  icon <- paste0(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\" ",
    "fill=\"currentColor\" class=\"bi\" viewBox=\"0 0 16 16\">",
    "<path d=\"M1 1h2\"/><path d=\"M4 4h2\"/>",
    "<use href=\"#other\"/><foreignObject><div>x</div></foreignObject>",
    "<animate attributeName=\"x\" to=\"1\"/></svg>"
  )
  expect_identical(
    subagent_display_html(icon),
    paste0(
      "<svg width=\"16\" height=\"16\" fill=\"currentColor\" class=\"bi\" ",
      "viewbox=\"0 0 16 16\"><path d=\"M1 1h2\"></path>",
      "<path d=\"M4 4h2\"></path></svg>"
    )
  )
})

test_that("styles stay scoped to the display's own prefixed ids", {
  html <- paste0(
    "<div id=\"tbl\"><style>",
    "#tbl td{color:red;background:url(https://t.example/p.gif)}",
    "#tbl th, #tbl td{padding:1px}",
    "body{display:none}",
    "#tbl ~ div{display:none}",
    "#other td{color:blue}",
    "@font-face{font-family:x;src:url(https://t.example/f.woff)}",
    "@media (max-width:600px){#tbl td{font-size:10px}body{margin:0}}",
    "</style><table><tr><td id=\"cell\">1</td></tr></table></div>",
    "<div id=\"chat\">spoof</div>"
  )
  safe <- subagent_display_html(html)
  prefix <- regmatches(safe, regexpr("deputy-display-[0-9a-f]{12}-", safe))
  expect_length(prefix, 1L)
  expect_match(
    safe,
    paste0(
      "<style>#",
      prefix,
      "tbl td{color:red}",
      "#",
      prefix,
      "tbl th,#",
      prefix,
      "tbl td{padding:1px}",
      "@media (max-width:600px){#",
      prefix,
      "tbl td{font-size:10px}}",
      "</style>"
    ),
    fixed = TRUE
  )
  expect_match(safe, paste0("<div id=\"", prefix, "tbl\">"), fixed = TRUE)
  expect_match(
    safe,
    paste0("<td id=\"", prefix, "cell\">1</td>"),
    fixed = TRUE
  )
  expect_match(
    safe,
    paste0("<div id=\"", prefix, "chat\">spoof</div>"),
    fixed = TRUE
  )
  expect_no_match(safe, "body|https://t.example|~|blue")
  # Another display with the same ids gets its own prefix.
  other <- subagent_display_html(html)
  expect_false(grepl(prefix, other, fixed = TRUE))
  expect_identical(
    subagent_display_html("<style>#x td{color:red}</style><p>no id</p>"),
    "<p>no id</p>"
  )
})

test_that("nested CSS rules can't escape a declaration", {
  nested <- paste0(
    "<div id=\"a\" style=\"color:red;a:b{} &{position:fixed;inset:0}\">",
    "<style>#a{a:b{} &{position:fixed;inset:0;z-index:99999} ",
    "& ~ *{display:none}}#a td{color:blue}</style>x</div>"
  )
  safe <- subagent_display_html(nested)
  expect_no_match(safe, "[{}].*position|fixed|display:none|~|&")
  expect_match(safe, "style=\"color:red\"", fixed = TRUE)
  expect_match(safe, "td{color:blue}", fixed = TRUE)
})

test_that("image functions can't fetch a quoted URL", {
  html <- paste0(
    "<div id=\"t\" style=\"color:red;",
    "background-image:image-set('https://t.example/a' 1x)\">",
    "<span style=\"background:-webkit-image-set('https://t.example/b' 1x)\">",
    "a</span><i style=\"list-style-image:src('https://t.example/c')\">b</i>",
    "<style>#t td{color:blue;",
    "background-image:image-set(\"https://t.example/d\" 1x)}</style></div>"
  )
  safe <- subagent_display_html(html)
  expect_no_match(safe, "t.example|image-set|src\\(")
  expect_match(safe, "style=\"color:red\"", fixed = TRUE)
  expect_match(safe, "td{color:blue}", fixed = TRUE)
})

test_that("url() references match in any case", {
  html <- paste0(
    "<svg width=\"10\" height=\"10\"><defs><linearGradient id=\"grad\">",
    "<stop offset=\"0\" stop-color=\"red\"/></linearGradient></defs>",
    "<rect width=\"10\" height=\"10\" style=\"fill:URL(#grad)\"/>",
    "<rect width=\"5\" height=\"5\" fill=\"Url(#grad)\" ",
    "style=\"stroke:URL(#host-page)\"/></svg>"
  )
  safe <- subagent_display_html(html)
  prefix <- regmatches(safe, regexpr("deputy-display-[0-9a-f]{12}-", safe))
  expect_length(prefix, 1L)
  expect_match(safe, paste0("fill:url(#", prefix, "grad)"), fixed = TRUE)
  expect_match(safe, paste0("fill=\"url(#", prefix, "grad)\""), fixed = TRUE)
  expect_no_match(safe, "host-page|URL\\(|Url\\(")
})

test_that("style sheets are scanned once, without nested group rules", {
  table <- "<table id=\"t\"><tr><td>1</td></tr></table>"
  safe <- subagent_display_html(paste0(
    table,
    "<style>@media print{#t td{color:blue}}",
    "@media screen{@media print{#t td{color:red}}}",
    "</style>"
  ))
  expect_match(safe, "@media print{#deputy-display-", fixed = TRUE)
  expect_match(safe, "td{color:blue}}</style>", fixed = TRUE)
  expect_no_match(safe, "red|screen")
  # Sheets that are too deep, too long or have too many rules go unread.
  rules <- strrep("#t td{color:red}", 1000L)
  safe <- subagent_display_html(paste0(table, "<style>", rules, "</style>"))
  expect_match(safe, "<style>", fixed = TRUE)
  dropped <- c(
    paste0(
      strrep("@media screen{", 5000L),
      "#t td{color:red}",
      strrep("}", 5000L)
    ),
    paste0(rules, "#t td{color:red}"),
    strrep("#t td{color:red}", 20000L)
  )
  for (css in dropped) {
    safe <- subagent_display_html(paste0(table, "<style>", css, "</style>"))
    expect_no_match(safe, "<style>", fixed = TRUE)
    expect_match(safe, "<td>1</td></tr></table>$")
  }
})

test_that("inline styles are checked in one pass, and long ones dropped", {
  long <- strrep("color:red;", 25000L)
  elapsed <- system.time(
    safe <- subagent_display_html(paste0("<span style=\"", long, "\">x</span>"))
  )[["elapsed"]]
  expect_match(safe, "^<span style=\"color:red;color:red;")
  # Declaration by declaration, this took seconds and grew quadratically.
  expect_lt(elapsed, 5)
  over <- strrep("color:red;", 30000L)
  expect_identical(
    subagent_display_html(paste0("<span style=\"", over, "\">x</span>")),
    "<span>x</span>"
  )
})

test_that("a rule's selectors are rewritten in one pass", {
  selectors <- paste(rep("#t", 80000L), collapse = ",")
  elapsed <- system.time(
    safe <- subagent_display_html(paste0(
      "<style>",
      selectors,
      "{color:red}</style><div id=\"t\">x</div>"
    ))
  )[["elapsed"]]
  expect_match(safe, "{color:red}</style>", fixed = TRUE)
  # Selector by selector, this took over 20 seconds.
  expect_lt(elapsed, 5)
})

test_that("Markdown displays are shown as inert HTML", {
  skip_if_not_installed("commonmark")
  safe <- subagent_safe_display(list(
    title = "Measure",
    markdown = paste(
      "**Revenue** ![pixel](https://tracker.example/p.gif)",
      "<script>steal()</script>"
    )
  ))
  expect_null(safe$markdown)
  expect_match(safe$html, "<strong>Revenue</strong>", fixed = TRUE)
  expect_match(safe$html, "<img alt=\"pixel\"/>", fixed = TRUE)
  expect_no_match(safe$html, "tracker\\.example|<script")
  # Beside HTML of its own, the Markdown isn't shown at all.
  safe <- subagent_safe_display(list(
    html = "<b>60</b>",
    markdown = "![pixel](https://tracker.example/p.gif)"
  ))
  expect_null(safe$markdown)
  expect_match(safe$html, "<b>60</b>", fixed = TRUE)
  expect_no_match(safe$html, "tracker")
})

test_that("library hooks on the host page don't survive", {
  safe <- subagent_display_html(paste0(
    "<a data-bs-toggle=\"collapse\" data-bs-target=\"#host-panel\" ",
    "aria-expanded=\"false\" class=\"btn\">Toggle</a>",
    "<span class=\"suggestion  submit\" data-suggestion=\"Delete it\">Run</span>",
    "<span data-hx-get=\"/x\" data-controller=\"y\">z</span>"
  ))
  expect_identical(
    safe,
    paste0(
      "<a aria-expanded=\"false\" class=\"btn\">Toggle</a>",
      "<span class=\"submit\">Run</span><span>z</span>"
    )
  )
})

test_that("malformed and non-HTML input degrades to text or nothing", {
  expect_identical(subagent_display_html(""), "")
  expect_identical(subagent_display_html(NA_character_), "")
  expect_identical(subagent_display_html(c("a", "b")), "")
  expect_identical(
    subagent_display_html("a &nbsp;<b>b</b> <unknown-tag>c</unknown-tag>"),
    "a  <b>b</b> c"
  )
  expect_identical(
    subagent_display_html("<p>1 &lt; 2 &amp; <i>3</i></p>"),
    "<p>1 &lt; 2 &amp; <i>3</i></p>"
  )
})

test_that("HTML display fields are rebuilt and text fields kept", {
  display <- list(
    title = "<b onmouseover=\"x()\">Ran</b>",
    icon = "<script>x()</script>",
    html = "<div>ok</div>",
    footer = "<small>note</small>",
    markdown = "<script>left to the markdown renderer</script>",
    label = "<i>label</i>",
    show_request = FALSE
  )
  safe <- subagent_safe_display(display)
  expect_identical(safe$title, subagent_display_contain("<b>Ran</b>", "title"))
  expect_null(safe$icon)
  expect_identical(safe$html, subagent_display_contain("<div>ok</div>", "html"))
  expect_identical(
    safe$footer,
    subagent_display_contain("<small>note</small>", "footer")
  )
  # Markdown beside HTML of its own isn't shown.
  expect_null(safe$markdown)
  expect_identical(safe$label, display$label)
  expect_false(safe$show_request)
})

test_that("a title without markup is plain text rather than boxed HTML", {
  # shinychat also shows a title as text, for each call in a group, where a
  # box around it would appear as markup.
  title <- function(value) subagent_safe_display(list(title = value))$title
  expect_identical(
    title("Ran a trusted calculation"),
    "Ran a trusted calculation"
  )
  # Still escaped, because a card's header shows the title as HTML.
  expect_identical(
    title("Sales &amp; costs &lt; 5"),
    "Sales &amp; costs &lt; 5"
  )
  expect_identical(title("<script>x()</script>Ran"), "Ran")
  # A title long enough to stretch the conversation keeps its box.
  limit <- strrep("a", subagent_display_plain_title_limit)
  expect_identical(title(limit), limit)
  expect_match(title(paste0(limit, "a")), "^<span class=\"deputy-display\"")
  # Only titles are shown as text.
  expect_match(
    subagent_safe_display(list(footer = "note"))$footer,
    "^<span class=\"deputy-display\""
  )
})

test_that("each display field stays inside its own box", {
  display <- list(
    html = paste0(
      "<div style=\"position:absolute;inset:0;width:100vw;height:100vh;",
      "z-index:2147483647\">cover</div>",
      "<div style=\"height:100000000px\">tall</div>"
    ),
    title = "<span style=\"position:relative;top:-500px\">Ran</span>"
  )
  safe <- subagent_safe_display(display)
  # The body scrolls within a bounded height; header fields are clipped.
  expect_match(
    safe$html,
    paste0(
      "^<div class=\"deputy-display\" style=\"position:relative;",
      "overflow:auto;max-height:80vh;contain:paint;isolation:isolate\">",
      "<div style=.*cover</div>.*tall</div></div>$"
    )
  )
  expect_match(
    safe$title,
    paste0(
      "^<span class=\"deputy-display\" style=\"display:inline-block;",
      "position:relative;max-width:100%;max-height:4em;overflow:hidden;",
      "vertical-align:middle;contain:paint;isolation:isolate\">",
      ".*Ran</span></span>$"
    )
  )
})

test_that("the child panel renders retained displays inertly", {
  skip_if_not_installed("shinychat", "0.5.0")
  request <- ellmer::ContentToolRequest("call_1", "call_measure", list())
  result <- ellmer::ContentToolResult(
    value = "60",
    request = request,
    extra = list(
      display = list(
        title = "Ran a trusted calculation",
        html = "<div onclick=\"x()\"><strong>60</strong></div>"
      )
    )
  )
  safe <- subagent_chat_safe_content(result)
  expect_identical(
    safe@extra$display$html,
    subagent_display_contain("<div><strong>60</strong></div>", "html")
  )
  messages <- subagent_chat_messages(list(
    ellmer::AssistantTurn(list(request)),
    ellmer::UserTurn(list(result))
  ))
  expect_length(messages, 1L)
  rendered <- paste(
    vapply(
      messages[[1L]]$content,
      function(block) paste(unlist(block), collapse = " "),
      character(1)
    ),
    collapse = " "
  )
  expect_match(rendered, "<div><strong>60</strong></div>", fixed = TRUE)
  expect_no_match(rendered, "onclick", fixed = TRUE)
})
