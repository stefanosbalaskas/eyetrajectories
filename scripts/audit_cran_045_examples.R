# Audit documentation examples against CRAN feedback, 2026-12-11.
# Run from package root after installing THIS source with dependencies.
# No R/ or src/ edits. Only commit the resulting documentation after a pass.
args <- commandArgs(TRUE)
out <- if (length(args)) args[1L] else file.path(tempdir(), "cran-example-audit")
dir.create(out, recursive=TRUE, showWarnings=FALSE)
out <- normalizePath(out, winslash="/", mustWork=TRUE)
stopifnot(as.character(utils::packageVersion("eyetrajectories")) == "0.4.5")
Sys.setenv(RETICULATE_PYTHON="NA", ET_RUN_PYTHON_TESTS="false")
external <- c("et_bridge.Rd", "et_fpca.Rd", "et_input.Rd",
              "et_plotting.Rd", "et_workflows.Rd")
read_raw <- function(p) readBin(p, "raw", n=file.info(p)$size)
write_raw <- function(p,b) writeBin(b,p)
rd_tag <- function(x) attr(x,"Rd_tag",exact=TRUE)
collect <- function(x, tags) {
  if (!is.list(x)) return(list())
  if (length(rd_tag(x)) && rd_tag(x) %in% tags) return(list(x))
  unlist(lapply(x, collect, tags=tags), recursive=FALSE)
}
parse_rd <- function(p) tools::parse_Rd(p, encoding="UTF-8")
wrappers <- function(rd) {
  sections <- collect(rd, "\\examples")
  unlist(lapply(sections, collect, tags=c("\\dontrun","\\donttest")), recursive=FALSE)
}
# Byte-accurate source-reference edits, asserted against literal delimiters.
# Process from the end of the file so earlier byte offsets remain valid.
edit <- function(b, nodes, mode) {
  lf <- which(b == as.raw(10))
  starts <- c(0L,lf)
  spans <- lapply(nodes,function(node) {
    s <- as.integer(attr(node,"srcref",exact=TRUE))
    stopifnot(length(s)>=4L, s[1L]>=1L,s[3L]>=s[1L])
    first <- starts[s[1L]] + s[2L]
    last <- starts[s[3L]] + s[4L]
    token <- charToRaw(paste0(rd_tag(node),"{"))
    stopifnot(first>=1L,last<=length(b),last>=first+length(token),
      identical(b[seq.int(first,length.out=length(token))],token),
      identical(b[last],charToRaw("}")))
    list(first=first,last=last,token=token)
  })
  if (!length(spans)) return(b)
  for (v in spans[order(vapply(spans, "[[", numeric(1),"first"),decreasing=TRUE)]) {
    first <- v$first; last <- v$last
    body <- if (last>first+length(v$token)) b[seq.int(first+length(v$token),last-1L)] else raw()
    replacement <- if(mode=="unwrap") body else c(charToRaw("\\donttest{"),body,charToRaw("}"))
    b <- c(if(first>1L) b[seq_len(first-1L)] else raw(), replacement,
           if(last<length(b)) b[seq.int(last+1L,length(b))] else raw())
  }
  b
}
# Fixture: verify exact byte slicing and preservation of nested R braces.
fixture <- tempfile(fileext=".Rd")
writeLines(c("\\name{audit_fixture}","\\alias{audit_fixture}","\\title{Fixture}",
  "\\description{Fixture}","\\examples{","\\dontrun{","if (TRUE) { 1 + 1 }","}","}"),fixture)
fb <- read_raw(fixture)
fn <- wrappers(parse_rd(fixture))
stopifnot(length(fn)==1L)
write_raw(fixture,edit(fb,fn,"unwrap"))
stopifnot(!length(wrappers(parse_rd(fixture))),
          grepl("if (TRUE) { 1 + 1 }",rawToChar(read_raw(fixture)),fixed=TRUE))
write_raw(fixture,edit(fb,fn,"donttest"))
stopifnot(identical(rd_tag(wrappers(parse_rd(fixture))[[1L]]),"\\donttest"))
unlink(fixture)

child <- file.path(out,"run_one.R")
writeLines(c(
  'a <- commandArgs(TRUE)',
  'library(eyetrajectories)',
  'setwd(a[2L]); set.seed(42L)',
  't <- system.time(source(a[1L], local=new.env(parent=globalenv()), echo=FALSE))',
  'if (grDevices::dev.cur() > 1L) grDevices::graphics.off()',
  'writeLines(as.character(unname(t["elapsed"])), a[3L])'
),child)
run_one <- function(example, name, rep) {
  work <- tempfile("cran-example-"); dir.create(work)
  on.exit(unlink(work,recursive=TRUE),add=TRUE)
  tm <- file.path(work,"elapsed.txt")
  log <- file.path(out,paste0(name,"-",rep,".log"))
  # Hard wall timeout; errors/timeouts are blockers, never marked donttest.
  status <- suppressWarnings(system2(file.path(R.home("bin"),"Rscript"),
    c("--vanilla",shQuote(child),shQuote(example),shQuote(work),shQuote(tm)),
    stdout=log,stderr=log,timeout=120))
  if (!identical(as.integer(status),0L) || !file.exists(tm))
    return(NA_real_)
  as.numeric(readLines(tm,warn=FALSE)[1L])
}
files <- sort(list.files("man",pattern="\\.Rd$",full.names=TRUE))
stopifnot(length(files)==199L)
rows <- list(); patches <- list()
for (p in files) {
  name <- basename(p)
  rd <- parse_rd(p); nodes <- wrappers(rd)
  before <- vapply(nodes,rd_tag,character(1))
  count_run <- sum(before=="\\dontrun")
  count_test <- sum(before=="\\donttest")
  b <- read_raw(p); proposed <- b; elapsed <- c(NA_real_,NA_real_)
  action <- "no_examples"
  reason <- ""
  if (length(nodes)) {
    if (name %in% external) {
      # These five inspected topics call the separately installed Python
      # backend and cannot be executed in a native-only R check.
      stopifnot(all(before=="\\dontrun"))
      action <- "external_python_dontrun"
      reason <- "Requires separately installed Python and eyetrajectoriespy."
      stopifnot(grepl("Requires a working Python installation with the eyetrajectoriespy package.",
                      rawToChar(b),fixed=TRUE))
      if (name=="et_plotting.Rd")
        stopifnot(grepl('tempfile(fileext = ".png")',rawToChar(b),fixed=TRUE))
    } else {
      candidate <- tempfile(fileext=".Rd")
      write_raw(candidate, edit(b,nodes,"unwrap"))
      cand_rd <- parse_rd(candidate)
      stopifnot(!length(wrappers(cand_rd)))
      ex <- file.path(out,paste0(name,".R"))
      tools::Rd2ex(cand_rd,out=ex,commentDontrun=TRUE,commentDonttest=FALSE)
      elapsed <- vapply(1:2,function(i) run_one(ex,name,i),numeric(1))
      if (any(!is.finite(elapsed))) {
        action <- "BLOCKED"
        reason <- "Example failed or timed out; inspect per-run logs and fix manually."
      } else if (max(elapsed)<4.5) {
        action <- "unwrap"
        proposed <- read_raw(candidate)
        reason <- "Both isolated runs below 4.5 seconds (margin below CRAN 5s)."
      } else {
        action <- "donttest"
        proposed <- edit(b,nodes,"donttest")
        reason <- "Executable; retained long-example wrapper or conservative timing margin."
      }
      unlink(candidate)
    }
  } else if (length(collect(rd,"\\examples"))) {
    ex <- file.path(out,paste0(name,".R"))
    tools::Rd2ex(rd,out=ex,commentDontrun=TRUE,commentDonttest=FALSE)
    elapsed <- vapply(1:2,function(i) run_one(ex,name,i),numeric(1))
    if (any(!is.finite(elapsed))) {
      action <- "BLOCKED"
      reason <- "Previously unwrapped example failed or timed out."
    } else if (max(elapsed)>=5) {
      action <- "BLOCKED"
      reason <- "Previously unwrapped example takes >=5 seconds; reduce to a toy example."
    } else {
      action <- "unwrapped_pass"
      reason <- "Previously unwrapped executable topic passed twice."
    }
  }
  if (!identical(b,proposed)) {
    tmp <- tempfile(fileext=".Rd"); write_raw(tmp,proposed)
    new_rd <- parse_rd(tmp)
    # Verify the executable R code is unchanged by wrapper-only edits.
    # Python plot output is intentionally redirected to a temp path.
    if (!(name %in% external)) {
      ex1 <- tempfile(); ex2 <- tempfile()
      tools::Rd2ex(rd,out=ex1,commentDontrun=FALSE,commentDonttest=FALSE)
      tools::Rd2ex(new_rd,out=ex2,commentDontrun=FALSE,commentDonttest=FALSE)
      stopifnot(identical(parse(ex1,keep.source=FALSE),parse(ex2,keep.source=FALSE)))
      unlink(c(ex1,ex2))
    }
    unlink(tmp); patches[[p]] <- proposed
  }
  rows[[length(rows)+1L]] <- data.frame(file=p,dontrun=count_run,donttest=count_test,
      seconds1=elapsed[1L],seconds2=elapsed[2L],action=action,reason=reason)
  utils::write.csv(do.call(rbind,rows),file.path(out,"example-audit.csv"),row.names=FALSE)
  cat(name,action,paste(elapsed,collapse="/"),"\n")
}
audit <- do.call(rbind,rows)
stopifnot(nrow(audit)==199L)
if (any(audit$action=="BLOCKED")) stop("Unresolved examples; no edits applied. Inspect audit CSV/logs.")
for (p in names(patches)) write_raw(p,patches[[p]])
for (p in files) {
  nodes <- wrappers(parse_rd(p))
  if (!(basename(p) %in% external))
    stopifnot(!any(vapply(nodes,rd_tag,character(1))=="\\dontrun"))
}
cat("CRAN_EXAMPLE_AUDIT_PASS",nrow(audit),"topics;",length(patches),"changed\n")
