git-secret-guard scan: LLM pass
After trufflehog and betterleaks, the scan also asks an LLM for sensitive information they cannot match by pattern, in every commit of the history, the staged changes and the work tree.
What is sent, through the {adapter} command-line tool on this machine and to the LLM provider that tool is configured for:
  - the rows each commit adds and the names of the files it adds, never two commits in one request, and the same for the staged changes and the work tree;
  - the message of each commit, trailers included (Signed-off-by:, Co-authored-by: and the like name people and their emails);
  - up to 3 unchanged context rows on each side of every change;
  - the paths of the changed files that already exist;
  - the descriptions and globs of the repository's .sensitive-info-allow file at HEAD.
A row, file name or message line a scanner flags is never sent, also when an exemption at HEAD hides the finding: it is sent as [withheld] or left out.
Paths that HEAD's .secret-scan-ignore excludes are not sent. Not sent: removed rows, and the author and committer recorded in each commit's header (a name or email in the message or a row is sent).
This run shows this notice and sends nothing; the next scan sends. git-secret-guard scan --dry-run shows what a scan would send and an estimate of its cost.
Scan without the LLM:                 git-secret-guard scan --no-llm
Switch it off for every repository:   git-secret-guard llm-scan disable
Switch it off for one repository:     git config --local gsg.llmScan false
