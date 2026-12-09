git-secret-guard: new LLM check
After trufflehog and betterleaks pass a commit, git-secret-guard also asks an LLM for sensitive information they cannot match by pattern.
What is sent, through the {adapter} command-line tool on this machine and to the LLM provider that tool is configured for:
  - the rows the commit adds and the names of the files it adds;
  - up to 3 unchanged context rows on each side of every change (a context row a scanner flags is sent as [withheld]); when a change is sent in several parts, each later part repeats up to 3 rows of it from the end of the part before;
  - the paths of the changed files that already exist, as they stand at HEAD;
  - the descriptions and globs of your repository's .sensitive-info-allow file at HEAD.
Added rows, new file names and context rows are sent only after both scanners passed them; a row a scanner lets through by its own allow marker or a HEAD allowlist is sent too.
Paths that HEAD's .secret-scan-ignore excludes are not sent. Existing file paths and the .sensitive-info-allow text are already committed at HEAD and are sent as they are.
Not sent: removed rows, the commit message, and your name and email as author or committer metadata. A name or email that appears inside a row the commit adds is part of that row and is sent with it.
The first commit that would send something shows this notice and sends nothing; later commits are checked.
Switch it off for every repository: git-secret-guard llm-scan disable
Switch it off for one repository:   git config --local gsg.llmScan false
