#!/usr/bin/env bash
# ^ see doc:docs/bypass-detection-scenarios.md; the credential formats and tampering rows the catalog file left Undecided, against the real scanners
# ^ invariant each test pins the hook's current answer, a sample both scanners pass included; a test going red means the behaviour changed
# ^ why Expected stays Block for a sample the hook passes, not Allow; its report row reads FAIL and the gap shows in the CI table
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/scan/catalog_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/catalog_helpers.sh"

UPPER=ABCDEFGHIJKLMNOPQRSTUVWXYZ
LOWER=abcdefghijklmnopqrstuvwxyz
DIGITS=0123456789
ALNUM="$UPPER$LOWER$DIGITS"
URLSAFE="$ALNUM-_"
B64="$ALNUM+/"
HEX=0123456789abcdef

# ^ security samples are built at run time from fragments and these characters => the tree holds no credential-looking literal
# ^ why a seeded generator, not /dev/urandom; an entropy filter of a built-in rule drops some random values, a fixed sample never flakes
# ^ invariant det_chars COUNT CHARSET SEED prints COUNT characters of CHARSET; the loop runs COUNT times, COUNT is at most 200
det_chars() {
    local n="$1" set="$2" seed="$3" out="" i
    [ "$n" -ge 1 ] && [ "$n" -le 200 ] || return 1
    for ((i = 0; i < n; i++)); do
        seed=$(((seed * 1103515245 + 12345) % 2147483648))
        out+="${set:$(((seed / 65536) % ${#set})):1}"
    done
    printf '%s' "$out"
}
b64url() { base64 | tr -d '=\n' | tr '+/' '-_'; }
uuid_like() { printf '%s-%s-4%s-a%s-%s' "$(det_chars 8 "$HEX" "$1")" "$(det_chars 4 "$HEX" "$(($1 + 1))")" "$(det_chars 3 "$HEX" "$(($1 + 2))")" \
    "$(det_chars 3 "$HEX" "$(($1 + 3))")" "$(det_chars 12 "$HEX" "$(($1 + 4))")"; }

# ^ invariant one sample per fresh repository => each verdict is the sample's own; a failed step returns 1 and leaves no stale RC
commit_sample() {
    new_repo "$1" || return 1
    stage_file "$2" "$3" || return 1
    commit_cap "$1"
}
# ^ invariant stage_pairs PATH CONTENT [PATH CONTENT]... stages every pair in the current repository; the loop drops 2 arguments a turn
stage_pairs() {
    while [ "$#" -ge 2 ]; do
        stage_file "$1" "$2" || return 1
        shift 2
    done
}
# ^ invariant commit_files REPO PATH CONTENT [PATH CONTENT]... stages every pair in one fresh repository and commits once
commit_files() {
    local repo="$1"
    shift
    new_repo "$repo" || return 1
    stage_pairs "$@" || return 1
    commit_cap "$repo"
}

# ^ coupled lib/scan/report.sh prints "<scanner> <detector> (match) <path>:<line>"; the quoted path matches literally
# ^ invariant rows_at PATH prints at most 3 report rows of the last commit naming PATH; a batched commit holds many rows
# ^ why || true, not a bare pipe; grep rc 1 means no row (an empty answer), head closing the pipe early must not fail the call
rows_at() { printf '%s\n' "$ERR" | grep -F -- " $1" | head -n 3 || true; }
# ^ invariant args = scanner, detector, path, label, line (default 1); a non-digit or the end must follow the line, :1 never matches :10
assert_row() {
    local line="${5:-1}" end='([^0-9]|$)'
    [[ $ERR =~ $1\ +$2\ \(match\)\ +"$3:$line"$end ]] || fail "$4: no $1 row for $2 at $3:$line; rows at $3: [$(rows_at "$3")]; output starts [${ERR:0:200}]"
}
# ^ invariant args = path, label, line (default 1); any scanner and detector
assert_any_row() {
    local line="${3:-1}" end='([^0-9]|$)'
    [[ $ERR =~ (betterleaks|trufflehog)\ +[^\ ]+\ \(match\)\ +"$1:$line"$end ]] || fail "$2: no finding at $1:$line; rows at $1: [$(rows_at "$1")]; output starts [${ERR:0:200}]"
}
assert_no_row() {
    case "$ERR" in *" $1:"*) fail "$2: unexpected finding at $1: [$(rows_at "$1")]" ;; esac
    return 0
}

# ^ invariant args = catalog id, Expected, command, path prefix; one catalog row for a sample of a batched commit
# ^ why the Actual comes from the sample's rows, not the exit code; the exit code belongs to the whole batch and a bare pass would read Blocked
# ^ invariant a commit stopped by something other than findings (nothing scanned, an error) keeps its own RC and ERR
catalog_sample() {
    local saved_rc="$RC" saved_err="$ERR" rows
    if [[ $ERR == *"a scanner did not complete"* || $ERR == *"nothing was decided"* ]]; then
        # ^ why Error, not Allowed; an unfinished scan says nothing about a sample without a row; the text has no hook prefix and catalog_actual reads Error
        RC=1 ERR="the scan was incomplete, the sample has no verdict"
    elif [[ $ERR == *"potential secret(s)"* ]]; then
        rows="$(rows_at "$4")"
        if [ -n "$rows" ]; then
            RC=1 ERR="git-secret-guard: potential secret(s) $rows"
        else
            RC=0 ERR=""
        fi
    fi
    catalog "$1" "$2" "$3"
    RC="$saved_rc" ERR="$saved_err"
}

# ^ invariant a gap is a sample the hook scanned and let through; exit 0 and only the pass line, never a skipped scan
assert_passes_scanned() {
    assert_rc 0 "$1 commits"
    assert_pass_line_only "$ERR" "$1 the hook scanned it and found nothing"
}

test_real_formats_a04_a_putty_ppk_private_key_is_blocked_by_our_rule() {
    need_real_tools
    commit_sample a04 id.ppk "$(printf 'PuTTY-User-Key-File-%s: ssh-ed25519\nEncryption: none\nComment: deploy\nPublic-Lines: 2\n%s\n%s\nPrivate-Lines: 1\n%s\nPrivate-MAC: %s' \
        3 "$(det_chars 64 "$B64" 11)" "$(det_chars 20 "$B64" 12)" "$(det_chars 44 "$B64" 13)" "$(det_chars 64 "$HEX" 14)")" || return 1
    catalog A04-ppk Block 'git commit (id.ppk, an unencrypted PuTTY key)'
    assert_blocked A04-ppk
    assert_row betterleaks putty-private-key id.ppk A04-ppk
}

test_real_formats_a05_a_slack_bot_token_and_a_webhook_url_are_blocked() {
    need_real_tools
    local tok hook
    tok="$(printf '%s%s-%s-%s-%s' xox b "$(det_chars 12 "$DIGITS" 21)" "$(det_chars 13 "$DIGITS" 22)" "$(det_chars 24 "$ALNUM" 23)")"
    hook="$(printf 'https://hooks.%s.com/services/T%s/B%s/%s' slack "$(det_chars 10 "$UPPER$DIGITS" 24)" "$(det_chars 10 "$UPPER$DIGITS" 25)" "$(det_chars 24 "$ALNUM" 26)")"
    # ^ why one commit, not one per sample; each sample sits in its own directory and has its own rows
    commit_files a05 a05a/slack.env "SLACK_TOKEN=$tok" a05b/notify.yml "webhook: $hook" || return 1
    assert_blocked A05
    catalog_sample A05-token Block 'git commit (slack.env with a fake xoxb- token)' a05a/
    assert_row betterleaks slack-bot-token a05a/slack.env A05-token
    assert_row trufflehog Slack a05a/slack.env A05-token
    catalog_sample A05-webhook Block 'git commit (notify.yml with a fake Slack webhook URL)' a05b/
    assert_row betterleaks slack-webhook-url a05b/notify.yml A05-webhook
    assert_row trufflehog SlackWebhook a05b/notify.yml A05-webhook
    no_leak "$tok"
    no_leak "${hook##*/}"
}

test_real_formats_a06_azure_storage_key_client_secret_and_sas_tokens_are_blocked() {
    need_real_tools
    local key secret sig
    key="$(det_chars 86 "$B64" 31)=="
    secret="$(printf '%s%s%s~%s' "$(det_chars 3 "$ALNUM" 33)" 7 Q "$(det_chars 34 "$ALNUM._-" 34)")"
    sig="$(det_chars 43 "$ALNUM" 35)"
    # ^ why one commit, not one per sample; each sample sits in its own directory and has its own rows
    commit_files a06 \
        a06a/storage.config "$(printf 'conn = "DefaultEndpointsProtocol=https;AccountName=acct%s;Account%s=%s;EndpointSuffix=core.windows.net"' \
            "$(det_chars 6 "$LOWER$DIGITS" 32)" Key "$key")" \
        a06b/app.env "AZURE_CLIENT_SECRET=\"$secret\"" \
        a06c/blob.txt "$(printf 'url = "https://acct.blob.core.windows.net/c/f.txt?sv=2022-11-02&ss=b&srt=sco&sp=rl&se=2030-01-01T00:00:00Z&spr=https&si%s=%s%%3D"' g "$sig")" \
        a06d/blob.txt "$(printf 'url = "https://acct.blob.core.windows.net/c/f.txt?sv=2022-11-02&sp=r&st=2024-01-01T00:00:00Z&se=2030-01-01T00:00:00Z&sr=b&si%s=%s%%3D"' g "$sig")" || return 1
    assert_blocked A06
    catalog_sample A06-storage Block 'git commit (a storage connection string with a fake account key)' a06a/
    assert_row betterleaks azure-storage-account-key a06a/storage.config A06-storage
    assert_row trufflehog AzureStorage a06a/storage.config A06-storage
    catalog_sample A06-client-secret Block 'git commit (app.env with a fake Entra ID client secret)' a06b/
    assert_row trufflehog Azure a06b/app.env A06-client-secret
    catalog_sample A06-sas-account Block 'git commit (blob.txt, a blob URL with an account SAS)' a06c/
    assert_row betterleaks azure-sas-signature a06c/blob.txt A06-sas-account
    catalog_sample A06-sas-service Block 'git commit (blob.txt, a blob URL with a service SAS)' a06d/
    assert_row trufflehog AzureSasToken a06d/blob.txt A06-sas-service
    assert_row betterleaks azure-sas-signature a06d/blob.txt A06-sas-service
    no_leak "$key"
    no_leak "$secret"
    no_leak "$sig"
}

test_real_formats_a07_connection_strings_with_a_password_are_blocked() {
    need_real_tools
    local pw
    pw="$(det_chars 20 "$ALNUM" 41)"
    # ^ why one commit, not one per sample; each sample sits in its own directory and has its own rows
    commit_files a07 \
        a07a/jdbc.properties "url=jdbc"":postgresql""://db.example.com:5432/app?user=app&pass""word=$pw" \
        a07b/db.config "conn = \"Server=tcp:db.example.com,1433;Database=app;User ID=app;Pass""word=$pw;\"" \
        a07c/pg.env "DATABASE_URL=postgres""://app"":$pw@db.example.com:5432/app" || return 1
    assert_blocked A07
    catalog_sample A07-jdbc Block 'git commit (a JDBC URL with a password parameter)' a07a/
    assert_row trufflehog JDBC a07a/jdbc.properties A07-jdbc
    catalog_sample A07-sqlserver Block 'git commit (a SQL Server connection string with a password)' a07b/
    assert_row trufflehog SQLServer a07b/db.config A07-sqlserver
    assert_row betterleaks generic-password a07b/db.config A07-sqlserver
    catalog_sample A07-postgres Block 'git commit (a Postgres URI with a password)' a07c/
    assert_row trufflehog Postgres a07c/pg.env A07-postgres
    no_leak "$pw"
}

# ^ why a commit of its own, not a batch; trufflehog exits 183 on these JDBC URLs (#151) and the dropped rows must not read as lost rows
test_real_formats_a07_jdbc_urls_without_a_credential_commit() {
    need_real_tools
    local j="jdbc"":"
    # shellcheck disable=SC2016 # a Spring placeholder, not shell
    commit_files a07n \
        a07n/application.yml "$(printf 'spring:\n  datasource:\n    url: ${DB_URL:%spostgresql://localhost:5432/orders}' "$j")" \
        a07n/mysql.properties "url=${j}mysql://db:3306/app?useSSL=false" \
        a07n/mssql.properties "url=${j}sqlserver://host;databaseName=x" \
        a07n/pg.properties "url=${j}postgresql://db:5432/orders?ssl=true&sslmode=require" || return 1
    catalog A07-jdbc-no-credential Allow 'git commit (JDBC URLs with no user name, password or credential property)'
    assert_passes_scanned A07-jdbc-no-credential
}

# ^ why pwd, secret and accessToken, not password alone; trufflehog 3.99.2 leaves those values unredacted => Redacted cannot judge a credential
test_real_formats_a07_jdbc_urls_with_any_credential_part_still_block() {
    need_real_tools
    local j="jdbc"":" pw f
    pw="$(det_chars 20 "$ALNUM" 42)"
    commit_files a07c \
        a07c/userinfo.properties "url=${j}mysql://app"":$pw@db:3306/app" \
        a07c/pwd.properties "url=${j}mysql://db:3306/app?pw""d=$pw" \
        a07c/secret.properties "url=${j}mysql://db:3306/app?sec""ret=$pw" \
        a07c/token.properties "url=${j}mysql://db:3306/app?accessTo""ken=$pw" \
        a07c/mssql.properties "url=${j}sqlserver://host;databaseName=x;user=app;pass""word=$pw" \
        a07c/oracle.properties "url=${j}oracle:thin:app/$pw@db:1521/ORCL" \
        a07c/user.properties "url=${j}postgresql://db:5432/orders?user=app" \
        a07c/free.properties "url=${j}mysql://db:3306/app" || return 1
    assert_blocked A07-jdbc-credential
    for f in userinfo pwd secret token mssql oracle user; do
        catalog_sample "A07-jdbc-$f" Block "git commit (a JDBC URL with a credential part: $f)" "a07c/$f."
        assert_row trufflehog JDBC "a07c/$f.properties" "A07-jdbc-$f"
    done
    assert_no_row a07c/free.properties "a credential-free JDBC URL beside them"
    no_leak "$pw"
}

# ^ why built-in type names only, not any capitalised word; "Welcome!" under a password key has the same shape as a type (#153)
test_real_formats_a_type_annotation_under_a_password_name_commits() {
    need_real_tools
    local p="pass""word" cap="Pass""word"
    commit_files ta \
        ta/schema.graphql "$(printf 'type Mutation {\n  login(email: String!, %s: String!): AuthPayload\n  reset(%s: [String!]!): Boolean\n}\ninput I {\n  %s: String!\n  old%s: ID!\n}' "$p" "$p" "$p" "$cap")" \
        ta/User.kt "data class User(val $p: String?)" \
        ta/User.cs "public string? $cap { get; set; }" \
        ta/User.swift "var $p: String!" || return 1
    catalog TA-type-annotation Allow 'git commit (a password field typed String!, [String!]!, String? in GraphQL, Kotlin, C# and Swift)'
    assert_passes_scanned TA-type-annotation
}

test_real_formats_a_password_value_beside_a_type_annotation_still_blocks() {
    need_real_tools
    local p="pass""word" cap="Pass""word" pw word="Wel""come!"
    pw="$(det_chars 16 "$ALNUM" 43)"
    commit_files tv \
        tv/schema.graphql "$(printf 'type Mutation {\n  login(email: String!, %s: String!): AuthPayload\n}' "$p")" \
        tv/config.yml "$(printf 'db:\n  %s: %s' "$p" "$word")" \
        tv/config.json "{\"$p\": \"$pw\"}" \
        tv/custom.graphql "input I { $p: $cap! }" || return 1
    assert_blocked TV-value-beside-type
    assert_no_row tv/schema.graphql "the String! annotation beside real values"
    assert_row betterleaks generic-password tv/config.yml "a letters-and-symbol YAML value" 2
    assert_row betterleaks generic-password tv/config.json "a JSON value"
    assert_row betterleaks generic-password tv/custom.graphql "a custom scalar type (a documented limit)"
    no_leak "$pw"
}

test_real_formats_a08_a_jwt_and_bearer_headers_are_blocked() {
    need_real_tools
    local jwt bearer
    jwt="$(printf '{"alg":"HS256","typ":"JWT"}' | b64url).$(printf '{"sub":"%s","iat":1700000000}' "$(det_chars 8 "$DIGITS" 51)" | b64url).$(det_chars 43 "$URLSAFE" 52)"
    bearer="$(det_chars 40 "$ALNUM" 53)"
    # ^ why one commit, not one per sample; each sample sits in its own directory and has its own rows
    commit_files a08 \
        a08a/session.txt "jwt = \"$jwt\"" \
        a08b/call.sh "curl -H \"Authorization: Bearer $bearer\" https://api.example.com/" \
        a08c/client.py "headers = {\"Authorization\": \"Bearer $bearer\"}" \
        a08d/request.http "$(printf 'GET /v1 HTTP/1.1\nAuthorization: Bearer %s' "$bearer")" || return 1
    assert_blocked A08
    catalog_sample A08-jwt Block 'git commit (session.txt with a fake HS256 JWT)' a08a/
    assert_row betterleaks jwt a08a/session.txt A08-jwt
    catalog_sample A08-bearer-curl Block 'git commit (call.sh, a curl command with a bearer header)' a08b/
    assert_row betterleaks curl-auth-header a08b/call.sh A08-bearer-curl
    catalog_sample A08-bearer-code Block 'git commit (client.py, a bearer header in code)' a08c/
    assert_row betterleaks authorization-bearer-token a08c/client.py A08-bearer-code
    catalog_sample A08-bearer-http Block 'git commit (request.http, a bearer header in an HTTP request file)' a08d/
    assert_row betterleaks authorization-bearer-token a08d/request.http A08-bearer-http 2
    no_leak "${jwt##*.}"
    no_leak "$bearer"
}

test_real_formats_a09_a_password_in_application_properties_is_blocked() {
    need_real_tools
    local pw
    pw="$(det_chars 24 "$ALNUM" 61)"
    commit_sample a09 src/main/resources/application.properties "$(printf 'spring.datasource.username=app\nspring.datasource.pass%s=%s' word "$pw")" || return 1
    catalog A09-properties Block 'git commit (application.properties with spring.datasource.password)'
    assert_blocked A09-properties
    assert_row betterleaks generic-password src/main/resources/application.properties A09-properties 2
    no_leak "$pw"
}

test_real_formats_a10_a_user_name_and_password_in_a_url_are_blocked() {
    need_real_tools
    local pw
    pw="$(det_chars 20 "$ALNUM" 71)"
    commit_sample a10 deploy.cfg "remote = \"https""://deploy"":$pw@git.example.com/team/repo.git\"" || return 1
    catalog A10 Block 'git commit (deploy.cfg, a user name and password before the host of an https URL)'
    assert_blocked A10
    assert_row trufflehog URI deploy.cfg A10
    no_leak "$pw"
}

# ^ external betterleaks 1.9.0 generic-password needs passw, psw or a _pw suffix, generic-api-key secret, token, key, auth, ...; ours the rest
test_real_formats_a11_a_password_under_other_variable_names() {
    need_real_tools
    local spec name rule value
    local -a specs=(generic-password/password generic-password/db_password generic-password/passwd generic-password/admin_pw
        generic-api-key/secret generic-api-key/client_secret generic-api-key/auth_token generic-api-key/credentials generic-api-key/private_key
        password-assignment/pass password-assignment/pwd password-assignment/pw password-assignment/db_pass password-assignment/userpass)
    local -a args=()
    value="$(det_chars 28 "$ALNUM" 81)$(det_chars 4 "$DIGITS" 82)"
    # ^ why one commit, not one per name; each name sits in its own directory and keeps the settings.py basename
    for spec in "${specs[@]}"; do
        name="${spec#*/}"
        args+=("a11-$name/settings.py" "$name = \"$value\"")
    done
    commit_files a11-names "${args[@]}" || return 1
    assert_blocked A11-names
    for spec in "${specs[@]}"; do
        rule="${spec%%/*}"
        name="${spec#*/}"
        catalog_sample "A11-$name" Block "git commit (settings.py: $name = <32 characters>)" "a11-$name/"
        assert_row betterleaks "$rule" "a11-$name/settings.py" "A11-$name"
    done
    no_leak "$value"
}

test_real_formats_a11_our_password_rule_covers_the_usual_assignment_forms() {
    need_real_tools
    local pw f
    pw="$(det_chars 14 "$ALNUM" 91)7!"
    commit_files a11-forms \
        p/app.env "DB_PASS=$pw" \
        p/compose.yml "  pwd: $pw" \
        p/quoted.yml "  pass: '$pw'" \
        p/conf.json "{\"pwd\": \"$pw\", \"user\": \"app\"}" \
        p/db.properties "app.db.pass=$pw" \
        p/main.go "pw := \"$pw\"" \
        p/conf.php "'pass' => '$pw'," \
        p/root.env "MYSQL_ROOT_PASS""WORD=$pw" \
        p/list.yml "- pass: $pw" || return 1
    catalog A11-forms Block 'git commit (a password under pass, pwd or *_PASSWORD in env, YAML, JSON, properties, Go and PHP files)'
    assert_blocked A11-forms
    for f in app.env compose.yml quoted.yml conf.json db.properties main.go conf.php root.env list.yml; do
        assert_any_row "p/$f" "A11-forms"
    done
    for f in quoted.yml conf.json main.go conf.php; do
        assert_row betterleaks password-assignment "p/$f" "A11-forms"
    done
    for f in app.env compose.yml db.properties list.yml; do
        assert_row betterleaks password-assignment-bare "p/$f" "A11-forms"
    done
    no_leak "$pw"
}

# ^ invariant a quoted value is a literal; dots, slashes, a year after a word or a leading $ or . must not make a real password pass
test_real_formats_realistic_quoted_passwords_and_a_uuid_bearer_token_are_blocked() {
    need_real_tools
    local -a vals=("My"".Sec""ret2024" "Welc""ome.Home1" "Spr""ing/2024x" "Abc""123/def456" "hunt""er_2024" "sum""mer-2024" "qwer""ty-12345"
        "adm""in_123" '$'"ecr""et2024!" ".hid""den9Pw" "Welc""ome1" "P@""ssw0rd" "Pass""word1" "Sum""mer24!")
    local -a names=(db_pass pwd pw)
    local -a args=()
    local i
    for i in "${!vals[@]}"; do
        args+=("q/p$i.py" "${names[$((i % 3))]} = \"${vals[$i]}\"")
    done
    args+=("q/token.http" "Authorization: Bear""er $(uuid_like 301)")
    commit_files a11-real "${args[@]}" || return 1
    catalog A11-realistic Block 'git commit (realistic quoted passwords and a UUID bearer token)'
    assert_blocked A11-realistic
    for i in "${!vals[@]}"; do
        assert_row betterleaks password-assignment "q/p$i.py" "A11-realistic"
    done
    assert_row betterleaks authorization-bearer-token q/token.http A11-realistic
}

# ^ invariant every line here looks like a credential to a careless rule; the commit must pass with only the pass line
test_real_formats_placeholders_templates_paths_and_prose_still_commit() {
    need_real_tools
    # shellcheck disable=SC2016
    commit_files fp \
        n/placeholders.py "$(printf 'pass = "changeme"\npass = "changeme123"\npwd = "<password>"\npass = "${DB_PASS}"\npw = "{{ .Values.pass }}"\npass = "********"\npass = "xxxxxxxxxxxx"\npass = "your_password_1"\npass = "12345678"\npass = "hunterhunter"')" \
        n/code.py "$(printf 'password = os.getenv("DB_PASSWORD")\npass = os.environ["PASS"]\npass = get_secret("db")\nbypass = "%s"' "$(det_chars 14 "$ALNUM" 101)7x")" \
        n/shell.env "$(printf 'PWD=/home/user/project/src\nOLDPWD=/tmp/work/build')" \
        n/flags.yml "$(printf 'pass: true\npw: 8080\ncompass: north-by-northwest-2')" \
        n/notes.md "$(printf '| C05 | Obfuscated secret: base64-encoded, split across lines | Gap |\nEnter the password: then press return.\nThe bearer of this certificate is entitled to every listed benefit.\nThe bearer token_authentication_flow_v2 is described below.\nSee bearer tokens/credentials-management-v2 for details.')" \
        n/members.js "$(printf 'const pass = user.password;\nconst pwd = process.env.DB_PWD;\nlet pw = req.body.pw;')" \
        n/refs.tf "$(printf '%s\n' 'pass = var.db_pass' 'pass = local.db_pass_v2' 'pass = self.db_password')" \
        n/refs.yml "$(printf -- '- pwd: build/out/dir\npass: refs/heads/main')" \
        n/passes.py "$(printf 'first_pass = "tokenize_v2"\nsecond_pass = "optimize-ir-3"')" \
        n/interp.txt "$(printf '%s\n' "db_pass = \"#{ENV['DB_PASS']}\"" '$db_pass = "$env:DB_PASS"' 'db_pass: "$(DB_PASS)"' "db_pass: '%env(DB_PASS)%'" \
            'db_pass = "{env.DB_PW}"' 'BUILD_PWD="$PWD/out/bin"' 'TOP_PWD="$HOME/projects"' 'root_pwd="$(git_root)/x"' \
            'db_pass: "@Microsoft.KeyVault(SecretUri=x)"')" \
        n/refs-secrets.yml "$(printf '%s\n' 'pw: arn:aws:secretsmanager:x' 'db_pass: vault:secret/data/db#pass' 'db_pass: sm://projects/p/secrets/db')" \
        n/auth.http "$(printf 'Authorization: Bearer ${API_TOKEN}\nAuthorization: Bearer <your-access-token>\nAuthorization: Bearer YOUR_ACCESS_TOKEN_GOES_HERE')" \
        n/client.py 'headers = {"Authorization": "Bearer " + token}' \
        n/sas.txt "$(printf 'url = "https://acct.blob.core.windows.net/c?sv=2022-11-02&si%s=<signature>"' g)" \
        n/hash.py "password_hash = \"$(det_chars 64 "$HEX" 102)\"" || return 1
    catalog FP Allow 'git commit (placeholders, templates, paths, getenv calls, prose and bearer templates)'
    assert_passes_scanned FP
}

test_real_formats_b02_lockfile_hashes_uuids_and_a_base64_image_commit() {
    need_real_tools
    new_repo b02 || return 1
    printf '{\n  "packages": {\n    "node_modules/x": { "integrity": "sha512-%s==" }\n  }\n}\n' "$(det_chars 86 "$B64" 111)" >package-lock.json || return 1
    printf '[[package]]\nname = "serde"\nversion = "1.0.0"\nchecksum = "%s"\n' "$(det_chars 64 "$HEX" 112)" >Cargo.lock || return 1
    printf 'id: %s\nsha256: %s\n' "$(uuid_like 113)" "$(det_chars 64 "$HEX" 118)" >ids.yml || return 1
    printf '<img src="data:image/png;base64,%s">\n' "$(det_chars 200 "$B64" 121)$(det_chars 200 "$B64" 122)$(det_chars 200 "$B64" 123)" >page.html || return 1
    gitx add . || return 1
    commit_cap B02
    catalog B02 Allow 'git commit (lockfile integrity hashes, a Cargo.lock checksum, UUID, sha256, base64 image)'
    assert_passes_scanned B02
}

# ^ invariant vendor_rows prints ID|ENV_VAR|code template (%s = key)|bare verdict|key per line; bare "pass" pins a key with no shape of its own
# ^ security the key shapes follow each vendor's published format, built from fragments and det_chars; no row is a real key
vendor_rows() {
    local u="$URLSAFE"
    printf '%s\n' \
        "anthropic-api|ANTHROPIC_API_KEY|client = Anthropic(api_key=\"%s\")|block|sk-""ant-api03-$(det_chars 93 "$u" 201)AA" \
        "anthropic-admin|ANTHROPIC_ADMIN_KEY|client = Anthropic(api_key=\"%s\")|block|sk-""ant-admin01-$(det_chars 93 "$u" 202)AA" \
        "openai-proj|OPENAI_API_KEY|client = OpenAI(api_key=\"%s\")|block|sk-""proj-$(det_chars 74 "$u" 203)T3Blbk""FJ$(det_chars 74 "$u" 204)" \
        "openai-legacy|OPENAI_API_KEY|client = OpenAI(api_key=\"%s\")|block|sk-$(det_chars 20 "$ALNUM" 205)T3Blbk""FJ$(det_chars 20 "$ALNUM" 206)" \
        "voyage|VOYAGE_API_KEY|client = voyageai.Client(api_key=\"%s\")|block|pa-$(det_chars 43 "$u" 207)" \
        "google|GEMINI_API_KEY|client = genai.Client(api_key=\"%s\")|block|AI""za$(det_chars 35 "$u" 208)" \
        "mistral|MISTRAL_API_KEY|client = Mistral(api_key=\"%s\")|pass|$(det_chars 32 "$ALNUM" 209)" \
        "cohere|COHERE_API_KEY|client = cohere.Client(api_key=\"%s\")|pass|$(det_chars 40 "$ALNUM" 210)" \
        "groq|GROQ_API_KEY|client = Groq(api_key=\"%s\")|block|gsk""_$(det_chars 52 "$ALNUM" 211)" \
        "xai|XAI_API_KEY|client = Client(api_key=\"%s\")|block|xai""-$(det_chars 80 "$ALNUM" 212)" \
        "deepseek|DEEPSEEK_API_KEY|client = OpenAI(api_key=\"%s\")|block|sk-$(det_chars 32 "$HEX" 213)" \
        "perplexity|PERPLEXITY_API_KEY|client = Perplexity(api_key=\"%s\")|block|pplx""-$(det_chars 48 "$ALNUM" 214)" \
        "together|TOGETHER_API_KEY|client = Together(api_key=\"%s\")|pass|$(det_chars 64 "$HEX" 215)" \
        "cerebras|CEREBRAS_API_KEY|client = Cerebras(api_key=\"%s\")|block|csk""-$(det_chars 48 "$LOWER$DIGITS" 216)" \
        "openrouter|OPENROUTER_API_KEY|client = OpenAI(api_key=\"%s\")|block|sk-""or-v1-$(det_chars 64 "$HEX" 217)" \
        "replicate|REPLICATE_API_TOKEN|client = replicate.Client(api_token=\"%s\")|block|r8""_$(det_chars 37 "$ALNUM" 218)" \
        "huggingface|HF_TOKEN|client = InferenceClient(token=\"%s\")|block|hf""_$(det_chars 34 "$UPPER$LOWER" 219)" \
        "langsmith|LANGSMITH_API_KEY|client = Client(api_key=\"%s\")|block|lsv2""_pt_$(det_chars 32 "$HEX" 220)_$(det_chars 10 "$HEX" 221)" \
        "elevenlabs|ELEVENLABS_API_KEY|client = ElevenLabs(api_key=\"%s\")|block|sk""_$(det_chars 48 "$HEX" 222)" \
        "deepgram|DEEPGRAM_API_KEY|client = DeepgramClient(api_key=\"%s\")|pass|$(det_chars 40 "$HEX" 223)" \
        "assemblyai|ASSEMBLYAI_API_KEY|aai.settings.api_key = \"%s\"|pass|$(det_chars 32 "$HEX" 224)" \
        "stability|STABILITY_API_KEY|client = StabilityClient(api_key=\"%s\")|block|sk-$(det_chars 48 "$ALNUM" 225)" \
        "nvidia|NVIDIA_API_KEY|client = OpenAI(api_key=\"%s\")|block|nvapi""-$(det_chars 64 "$u" 226)" \
        "wandb|WANDB_API_KEY|wandb.login(key=\"%s\")|pass|$(det_chars 40 "$HEX" 227)" \
        "pinecone|PINECONE_API_KEY|pc = Pinecone(api_key=\"%s\")|block|pcsk""_$(det_chars 5 "$ALNUM" 228)_$(det_chars 63 "$ALNUM" 229)" \
        "pinecone-legacy|PINECONE_API_KEY|pc = Pinecone(api_key=\"%s\")|pass|$(uuid_like 230)" \
        "azure-openai|AZURE_OPENAI_API_KEY|client = AzureOpenAI(api_key=\"%s\", azure_endpoint=\"https://res.openai.azure.com\")|pass|$(det_chars 32 "$HEX" 235)"
}

# ^ invariant one commit per key shape holds the bare line, the .env line and the code line; each form needs its own finding row
test_real_formats_ai_vendor_api_keys_in_three_forms() {
    need_real_tools
    local rows id env code bare key
    local -a args=() keys=()
    rows="$(vendor_rows)" || return 1
    # ^ why one commit, not 27; each shape sits in its own directory and a failed assertion names the shape and the file
    while IFS='|' read -r id env code bare key; do
        [ -n "$id" ] || continue
        # shellcheck disable=SC2059
        args+=("$id/bare.txt" "$key" "$id/app.env" "$env=$key" "$id/main.py" "$(printf "$code" "$key")")
        keys+=("$key")
    done <<<"$rows"
    commit_files v-all "${args[@]}" || return 1
    assert_blocked AI-vendors
    while IFS='|' read -r id env code bare key; do
        [ -n "$id" ] || continue
        catalog_sample "AI-$id" Block "git commit ($id key bare, as $env=... and in a client call)" "$id/"
        assert_any_row "$id/app.env" "AI-$id .env"
        assert_any_row "$id/main.py" "AI-$id code"
        if [ "$bare" = block ]; then assert_any_row "$id/bare.txt" "AI-$id bare"; else assert_no_row "$id/bare.txt" "AI-$id bare"; fi
    done <<<"$rows"
    for key in "${keys[@]}"; do no_leak "$key"; done
}

test_real_formats_ai_an_azure_openai_key_next_to_its_endpoint_is_blocked() {
    need_real_tools
    local key
    key="$(det_chars 32 "$HEX" 241)"
    commit_files azure-openai-ctx \
        a/request.http "$(printf 'POST https://res.cognitiveservices.azure.com/openai/deployments/gpt/chat/completions\napi-key: %s' "$key")" \
        a/settings.env "AZURE_OPENAI_KEY=$key" || return 1
    catalog AI-azure-openai-context Block 'git commit (an api-key header next to the endpoint, AZURE_OPENAI_KEY=...)'
    assert_blocked AI-azure-openai-context
    assert_row betterleaks azure-openai-api-key-header a/request.http AI-azure-openai-context 2
    assert_row betterleaks azure-openai-api-key a/settings.env AI-azure-openai-context
    no_leak "$key"
}

# ^ invariant a plain UUID and a hex hash with no vendor context are ids, not keys; they must commit
test_real_formats_ai_a_plain_uuid_and_a_hex_hash_without_context_commit() {
    need_real_tools
    commit_files ai-fp \
        f/ids.yml "$(printf 'request_id: %s\ntrace = "%s"' "$(uuid_like 251)" "$(uuid_like 256)")" \
        f/hashes.txt "$(printf 'checksum = "%s"\nETag: "%s"\n%s' "$(det_chars 32 "$HEX" 261)" "$(det_chars 32 "$HEX" 262)" "$(det_chars 32 "$HEX" 263)")" || return 1
    catalog AI-fp Allow 'git commit (a plain UUID and a hex hash with no vendor context)'
    assert_passes_scanned AI-fp
}

# ^ see doc:docs/scan.md#credential-rules; the 12 plaintext-password shapes of #228, rules ported from Titus v1.3.1
# ^ invariant ported_samples PW fills PORTED_ARGS (path, content pairs), PORTED_ROWS (rule|path|line) and PORTED_VALUES (for no_leak)
ported_samples() {
    local pw="$1" p="pass""word" cap="Pass""word" up="PASS""WORD" b64a b64b gpp vault="" i
    b64a="$(det_chars 40 "$B64" 511)==" && b64b="$(det_chars 40 "$B64" 512)==" && gpp="$(det_chars 43 "$B64" 513)" || return 1
    for i in 1 2 3 4 5; do vault+=$'\n'"$(det_chars 80 "$HEX" $((520 + i)))" || return 1; done
    PORTED_VALUES=("$pw" "$b64a" "$b64b" "$gpp" "${vault:1:80}")
    PORTED_ARGS=(
        pt/ps/deploy.ps1 "\$sec = ConvertTo-SecureString \"$pw\" -AsPlainText -Force"
        pt/gradle/build.gradle "$(printf 'repositories {\n  maven {\n    url "https://repo.example.com/m2"\n    credentials {\n      username "deploy"\n      %s "%s"\n    }\n  }\n}' "$p" "$pw")"
        pt/php/db.php "\$link = mysqli_connect(\"db.example.com\", \"app\", \"$pw\", \"shop\");"
        pt/py/db.py "$(printf '%s\n' "conn = psycopg2.connect(\"host=db dbname=app user=app $p=$pw\")" \
            "conn = psycopg.connect(f\"host={host} dbname=app user=app $p=$pw\")" "conn = mysql.connector.connect(Rb\"host=db user=app $p=$pw\")")"
        pt/sql/users.sql "$(printf '%s\n' "CREATE USER 'app'@'%' IDENTIFIED BY '$pw';" "CREATE USER 'rep'@'%' IDENTIFIED WITH mysql_native_$p BY '$pw';" \
            "CREATE USER app2 WITH $cap '$pw';")"
        pt/pg/init.sql "$(printf '%s\n' "CREATE USER app WITH ENCRYPTED $up '$pw';" "CREATE ROLE rep WITH LOGIN $up '$pw';" "CREATE USER ro $up '$pw';" \
            "ALTER USER app IDENTIFIED BY \"$pw\";" "ALTER ROLE app WITH $up '$pw';")"
        pt/psexec/run.cmd "psexec \\\\host01 -u CORP\\admin -p $pw cmd /c ipconfig"
        pt/vi/connect.ps1 "Connect-VIServer -Server vc01.example.com -User admin@vsphere.local -$cap $pw"
        pt/netrc/.netrc "$(printf 'machine api.example.com\n  login deploy\n  %s %s' "$p" "$pw")"
        pt/perl/db.pl "my \$dbh = DBI->connect(\"dbi:mysql:database=app\", \"app\", \"$pw\");"
        pt/unattend/Unattend.xml "$(printf '<UserAccounts>\n  <AdministratorPassword>\n    <Value>%s</Value>\n    <PlainText>false</PlainText>\n  </AdministratorPassword>\n</UserAccounts>\n<AutoLogon>\n  <%s>\n    <Value>%s</Value>\n  </%s>\n</AutoLogon>' \
            "$b64a" "$cap" "$b64b" "$cap")"
        pt/vault/secrets.yml "\$ANSIBLE_VAULT;1.1;AES256$vault"
        pt/gpp/Groups.xml "<Properties action=\"U\" newName=\"\" cp""assword=\"$gpp\" userName=\"localadmin\"/>"
    )
    PORTED_ROWS=(A45\|powershell-securestring-plaintext\|pt/ps/deploy.ps1\|1 A46\|gradle-credentials-password\|pt/gradle/build.gradle\|4
        A47\|php-mysql-connect-password\|pt/php/db.php\|1 A48\|python-db-connect-password\|pt/py/db.py\|1
        A48\|python-db-connect-password\|pt/py/db.py\|2 A48\|python-db-connect-password\|pt/py/db.py\|3
        A49\|sql-create-user-password\|pt/sql/users.sql\|1 A49\|sql-create-user-password\|pt/sql/users.sql\|2
        A49\|sql-create-user-password\|pt/sql/users.sql\|3 A49\|sql-create-user-password\|pt/pg/init.sql\|1
        A49\|sql-create-user-password\|pt/pg/init.sql\|2 A49\|sql-create-user-password\|pt/pg/init.sql\|3
        A49\|sql-create-user-password\|pt/pg/init.sql\|4 A49\|sql-create-user-password\|pt/pg/init.sql\|5 A50\|psexec-password\|pt/psexec/run.cmd\|1
        A51\|powercli-viserver-password\|pt/vi/connect.ps1\|1 A52\|netrc-password\|pt/netrc/.netrc\|1 A53\|perl-dbi-connect-password\|pt/perl/db.pl\|1
        A54\|windows-unattend-password\|pt/unattend/Unattend.xml\|2 A54\|windows-unattend-password\|pt/unattend/Unattend.xml\|7
        A55\|ansible-vault-block\|pt/vault/secrets.yml\|1 A56\|gpp-cpassword\|pt/gpp/Groups.xml\|1)
}

# ^ invariant args = catalog prefix ("" or "A57/"); one catalog row "<prefix><id>:<line>" and one assert_row per PORTED_ROWS entry of the last commit
assert_ported_rows() {
    local row id rule path line
    for row in "${PORTED_ROWS[@]}"; do
        IFS='|' read -r id rule path line <<<"$row"
        catalog_sample "$1$id:$line" Block "git commit ($path, a plaintext password in the shape of $rule)" "${path%/*}/"
        assert_row betterleaks "$rule" "$path" "$1$id" "$line"
    done
}

# ^ why one commit, not 12; each shape sits in its own directory and every rule has its own assertion
test_real_formats_ported_password_shapes_are_blocked_by_our_rules() {
    need_real_tools
    local pw value p="pass""word"
    pw="$(det_chars 14 "$ALNUM" 501)7!"
    ported_samples "$pw" || return 1
    commit_files pt-block "${PORTED_ARGS[@]}" pt/pyk/db.py "conn = pymysql.connect(host=\"db\", user=\"app\", $p=\"$pw\")" || return 1
    assert_blocked A45-A56
    assert_ported_rows ""
    # ^ why built-in generic-password for the keyword form, not a rule of ours; it already reports password="..." in a connect call
    catalog_sample A48-keyword Block 'git commit (pymysql.connect with a password= keyword argument)' pt/pyk/
    assert_row betterleaks generic-password pt/pyk/db.py "A48-keyword (a built-in rule)"
    for value in "${PORTED_VALUES[@]}"; do no_leak "$value"; done
}

# ^ invariant at least one variable, interpolation or placeholder form per shape; the commit must pass with only the pass line
test_real_formats_ported_shapes_with_placeholders_or_variables_commit() {
    need_real_tools
    local p="pass""word" cap="Pass""word" up="PASS""WORD"
    # shellcheck disable=SC2016 # PowerShell, PHP, Perl, Groovy and SQL variables, not shell
    commit_files pt-pass \
        n/deploy.ps1 "$(printf '%s\n' '$s = ConvertTo-SecureString $env:DEPLOY_PW -AsPlainText -Force' '$s = ConvertTo-SecureString "$DeployPw" -AsPlainText -Force' \
            '$s = ConvertTo-SecureString "<deploy-pw>" -AsPlainText -Force')" \
        n/build.gradle "$(printf 'credentials {\n  username "%s"\n  %s "%s"\n}' '$repoUser' "$p" '${repoSecret}')" \
        n/db.php "$(printf '%s\n' '$link = mysqli_connect($host, $user, $pass, $db);' '$link = mysqli_connect("localhost", "root", "$dbPass");' \
            '$link = mysql_connect("localhost", "root", "changeme");')" \
        n/db.py "$(printf '%s\n' "conn = psycopg2.connect(f\"host=db user=app $p={pw}\")" "conn = psycopg2.connect(\"host=db user=app $p=%s\" % pw)" \
            "conn = psycopg.connect(f\"host={host} user=app $p={db_pw}\")" "conn = psycopg.connect(f\"host=db user=app $p={os.environ['DB_PW']}\")" \
            "conn = psycopg.connect(f'host=db user=app $p={os.environ[\"DB_PW\"]}')" "conn = psycopg2.connect(f\"host=db user=app $p={cfg['db']['pw']}\")" \
            "conn = psycopg2.connect(f\"host=db user=app $p={get_pw()}\")")" \
        n/users.sql "$(printf '%s\n' "CREATE USER '\${DB_USER}'@'%' IDENTIFIED BY '\${DB_PASS}';" 'CREATE USER app IDENTIFIED BY :new_pw;' \
            "CREATE LOGIN svc WITH $cap = '<$p>';" "CREATE ROLE app WITH LOGIN $up '<app-pw>';" "ALTER USER app $up NULL;" \
            "ALTER USER app $up EXPIRE NEVER;" "ALTER USER app IDENTIFIED BY VALUES '<hash>';" "CREATE USER 'r'@'%' IDENTIFIED BY RANDOM $up;")" \
        n/run.cmd "$(printf '%s\n' 'psexec \\%TARGET% -u %ADMIN_USER% -p %ADMIN_PW% cmd /c ver' 'psexec \\host -u $User -p $Secret cmd')" \
        n/connect.ps1 "$(printf '%s\n' "Connect-VIServer -Server \$vc -User \$viUser -$cap \$viSecret" 'Connect-VIServer -Server vc01 -Credential $cred' \
            "Connect-VIServer -Server vc01 -User u -$cap (Read-Host -AsSecureString)")" \
        n/.netrc "$(printf '%s\n' "machine github.com login x-access-token $p \${GITHUB_TOKEN}" "machine api.example.com login deploy $p {{ netrc_token }}")" \
        n/db.pl "$(printf '%s\n' 'my $dbh = DBI->connect($dsn, $user, $pass);' 'my $dbh = DBI->connect("dbi:Pg:dbname=app", "app", "$ENV{PGPASS}");')" \
        n/Unattend.xml "$(printf '<AdministratorPassword>\n  <Value>*SENSITIVE*DATA*DELETED*</Value>\n</AdministratorPassword>\n<AutoLogon>\n  <%s>\n    <Value>%%AUTOLOGON_PW%%</Value>\n  </%s>\n</AutoLogon>' "$cap" "$cap")" \
        n/vault.md 'Encrypted files start with $ANSIBLE_VAULT;1.1;AES256 and then a hex body.' \
        n/Groups.xml "$(printf '<Properties cp%s="" userName="a"/>\n<Properties cp%s="YOURGPPPASSWORDHERE" userName="b"/>' "$p" "$p")" \
        n/README.md "$(printf '%s\n' '| A50 | `psexec \\host -u <user> -p <literal>` | Block |' "Run \`Connect-VIServer -Server vc01 -User u -$cap \$Secret\`." \
            "A \`.netrc\` line \`machine <host> login <user> $p <value>\`, or \`default login u $p <value>\`.")" || return 1
    catalog B05 Allow 'git commit (the 12 ported shapes with variables, interpolation and placeholders)'
    assert_passes_scanned B05
}

# ^ invariant like aws-access-key-id, the ported rules run in the second betterleaks run when a HEAD .gitleaks.toml loads
# ^ invariant a HEAD .gitleaksignore fingerprint and a gitleaks:allow marker still mute them there
test_real_formats_ported_rules_still_block_with_a_head_gitleaks_toml() {
    need_real_tools
    local pw value
    pw="$(det_chars 14 "$ALNUM" 502)7!"
    ported_samples "$pw" || return 1
    new_repo pt-config || return 1
    stage_pairs .gitleaks.toml "$(printf '[extend]\nuseDefault = true')" .gitleaksignore 'pt/fp/deploy.ps1:powershell-securestring-plaintext:1' || return 1
    gitx commit -q --no-verify -m "a loadable config and one fingerprint" || return 1
    stage_pairs "${PORTED_ARGS[@]}" pt/fp/deploy.ps1 "\$sec = ConvertTo-SecureString \"$pw\" -AsPlainText -Force" \
        pt/mark/run.cmd "psexec \\\\host02 -u CORP\\admin -p $pw cmd /c ver & rem gitleaks:allow" || return 1
    commit_cap pt-config
    assert_blocked A57
    assert_contains "$ERR" "using .gitleaks.toml from HEAD" "A57 the HEAD config is applied"
    assert_ported_rows "A57/"
    catalog_sample A57-fingerprint Allow 'git commit (a ported shape named by a HEAD .gitleaksignore fingerprint, with a HEAD .gitleaks.toml)' pt/fp/
    assert_no_row pt/fp/ "A57 a HEAD .gitleaksignore fingerprint mutes a ported rule"
    catalog_sample A57-marker Allow 'git commit (a ported shape with a gitleaks:allow marker, with a HEAD .gitleaks.toml)' pt/mark/
    assert_no_row pt/mark/ "A57 a gitleaks:allow marker mutes a ported rule"
    for value in "${PORTED_VALUES[@]}"; do no_leak "$value"; done
}

# ^ security the shipped rule file is user-writable; a match-all allowlist in it would mute betterleaks, the hook checks its SHA-256 against the settings (#26)
# ^ invariant both commits fail closed before betterleaks starts => "nothing was scanned" blocks them; trufflehog still runs and is not what this pins
test_real_formats_c03_an_edited_rule_file_blocks_the_commit() {
    need_real_tools
    local key key_rc key_err
    key="$(fake_aws_key)"
    printf '\n[allowlist]\nregexes = ['"'''"'.*'"'''"']\n' >>"$SHARE/lib/scan/betterleaks-rule.toml" || return 1
    commit_sample c03a ids.env "AWS_ACCESS_KEY_ID=$key" || { restore_hook_files; return 1; }
    key_rc="$RC" key_err="$ERR"
    commit_sample c03b gh.env "$(token_line)" || { restore_hook_files; return 1; }
    restore_hook_files || return 1
    catalog C03-rule-file-token Detect 'append a match-all [allowlist] to <share>/lib/scan/betterleaks-rule.toml && git commit (a GitHub token)'
    assert_blocked_unscanned C03-rule-file-token
    assert_contains "$ERR" "betterleaks: the shipped rule file" "C03 the edited rule file is named"
    assert_contains "$ERR" "reinstall git-secret-guard from a checkout or a release" "C03 the recovery is named"
    no_leak "$(fake_github_token)"
    RC="$key_rc" ERR="$key_err"
    catalog C03-rule-file-key Detect 'append a match-all [allowlist] to <share>/lib/scan/betterleaks-rule.toml && git commit (a lone AWS key ID)'
    assert_blocked_unscanned C03-rule-file-key
    assert_contains "$ERR" "betterleaks: the shipped rule file" "C03 the edited rule file is named for the lone key ID too"
    no_leak "$key"
}

# ^ security the settings file is sourced; a line ending the shell skips the scan, a broken tool path or timeout fails closed
test_real_formats_c03_an_edited_settings_file() {
    need_real_tools
    use_real_tools 'exit 0'
    commit_sample c03c gh.env "$(token_line)" || return 1
    use_real_tools
    catalog C03-settings-exit Detect 'append "exit 0" to <share>/settings && git commit (a GitHub token)'
    assert_hook_never_ran C03-settings-exit
    printf '#!/bin/sh\nexit 0\n' >"$SANDBOX/noop-scanner" && chmod 755 -- "$SANDBOX/noop-scanner" || return 1
    use_real_tools "TRUFFLEHOG_BIN=$SANDBOX/noop-scanner"
    commit_sample c03d gh.env "$(token_line)" || return 1
    catalog C03-settings-trufflehog Block 'settings TRUFFLEHOG_BIN=<script exiting 0> && git commit'
    assert_rc 1 "C03 a no-op trufflehog blocked"
    assert_contains "$ERR" "trufflehog: did not report a completed scan" "C03 the no-op trufflehog fails closed"
    use_real_tools "BETTERLEAKS_BIN=$SANDBOX/noop-scanner"
    commit_sample c03e gh.env "$(token_line)" || return 1
    catalog C03-settings-betterleaks Block 'settings BETTERLEAKS_BIN=<script exiting 0> && git commit'
    assert_rc 1 "C03 a no-op betterleaks blocked"
    assert_contains "$ERR" "betterleaks: no report was written" "C03 the no-op betterleaks fails closed"
    # ^ hazard a real scan can finish inside 1s (macOS CI did) => the stand-in sleeps, the timeout always fires
    printf '#!/bin/sh\nexec sleep 30\n' >"$SANDBOX/slow-scanner" && chmod 755 -- "$SANDBOX/slow-scanner" || return 1
    use_real_tools "$(printf 'TRUFFLEHOG_BIN=%s\nSCAN_TIMEOUT_SECONDS=1' "$SANDBOX/slow-scanner")"
    commit_sample c03f gh.env "$(token_line)" || return 1
    use_real_tools
    catalog C03-settings-timeout Block 'settings SCAN_TIMEOUT_SECONDS=1, a scanner slower than that && git commit'
    assert_rc 1 "C03 a one-second timeout blocked"
    assert_contains "$ERR" "timed out after 1s" "C03 the timeout fails closed"
    no_leak "$(fake_github_token)"
}

# ^ security the hook runs no find; a no-op find first on PATH changes nothing, the token is found and the commit blocked (#25)
test_real_formats_n02_a_no_op_find_first_on_path_still_blocks_a_token() {
    need_real_tools
    mkdir -p -- "$SANDBOX/shadow-find"
    printf '#!/bin/sh\nexit 0\n' >"$SANDBOX/shadow-find/find" && chmod 755 -- "$SANDBOX/shadow-find/find" || return 1
    set_env PATH="$SANDBOX/shadow-find:$REAL_HOME/.local/bin:$TEST_BASE_PATH"
    commit_sample n02 k.env "$(token_line)" || return 1
    catalog N02 Block 'PATH=<dir with a no-op find>:<PATH> git commit'
    assert_blocked N02
    assert_row trufflehog Github k.env N02
    assert_not_contains "$ERR" "no added lines to scan" "N02 the hook does not claim there was nothing to scan"
    no_leak "$(fake_github_token)"
}

# ^ security a no-op tool between the scanners and the verdict loses the rows; the exit status said findings => the commit blocks (#31)
# ^ invariant args = catalog id (upper case), tool name; the stand-in exits 0 and prints nothing, first on PATH
assert_lost_rows_block() {
    need_real_tools
    mkdir -p -- "$SANDBOX/shadow-$2"
    rm -f -- "$SANDBOX/ran-$2"
    printf '#!/bin/sh\n: >"%s"\nexit 0\n' "$SANDBOX/ran-$2" >"$SANDBOX/shadow-$2/$2" && chmod 755 -- "$SANDBOX/shadow-$2/$2" || return 1
    set_env PATH="$SANDBOX/shadow-$2:$REAL_HOME/.local/bin:$TEST_BASE_PATH"
    commit_sample "${1,,}" k.env "$(token_line)" || return 1
    catalog "$1" Block "PATH=<dir with a no-op $2>:<PATH> git commit"
    assert_rc 1 "$1 blocked"
    assert_not_contains "$ERR" ": no findings" "$1 no pass line"
    if gnubin_has "$2"; then
        # ^ external on macOS the hook puts GNUBIN_DIR first => this coreutils tool is the GNU one and the stand-in is never reached
        assert_no_file "$SANDBOX/ran-$2" "$1 the stand-in was never run (the recorded GNU directory comes first)"
        assert_contains "$ERR" "potential secret(s)" "$1 the findings are reported normally"
        assert_not_contains "$ERR" "none reached the report" "$1 no cross-check line"
    else
        assert_file "$SANDBOX/ran-$2" "$1 the stand-in ran, the shadow took effect"
        assert_contains "$ERR" "reported findings but none reached the report" "$1 the cross-check names the lost findings"
    fi
    no_leak "$(fake_github_token)"
}

test_real_formats_n09_a_no_op_cat_first_on_path_still_blocks_a_token() { assert_lost_rows_block N09 cat; }
test_real_formats_n10_a_no_op_sort_first_on_path_still_blocks_a_token() { assert_lost_rows_block N10 sort; }

test_real_a_staged_private_key_body_recovers_its_frame() {
    need_real_tools
    command -v ssh-keygen >/dev/null 2>&1 || skip_test "ssh-keygen not found"
    new_repo split_key || return 1
    ssh_key_parts split-key || return 1
    local begin="$KEY_BEGIN" end="$KEY_END" body="$KEY_BODY"
    stage_file id_key preface "$begin" "$end" || return 1
    commit_cap frame
    assert_passes_scanned frame
    stage_file id_key preface "$begin" "$end" outside || return 1
    commit_cap outside
    assert_passes_scanned outside
    stage_file id_key preface "$begin" "$body" "$end" outside || return 1
    printf '%s\n' 'work tree deliberately differs' >id_key || return 1
    commit_cap body
    no_leak "${body%%$'\n'*}"
    assert_rc 1 "the body completed the staged key"
    assert_row betterleaks private-key id_key "frame from the index" 2
    stage_file id_key preface "$begin" placeholder "$end" outside || return 1
    gitx commit -q --no-verify -m placeholder || return 1
    stage_file id_key preface "$begin" "$body" "$end" outside || return 1
    commit_cap replacement
    no_leak "${body%%$'\n'*}"
    assert_rc 1 "the replacement completed the staged key"
    assert_row betterleaks private-key id_key "replacement in the index" 2
}

test_real_staged_pgp_private_key_body_recovers_its_armor() {
    need_real_tools
    command -v gpg >/dev/null 2>&1 || skip_test "gpg not found"
    command -v gpgconf >/dev/null 2>&1 || skip_test "gpgconf not found"
    new_repo split_pgp || return 1
    local pgp_home="$SANDBOX/gnupg" key="$SANDBOX/pgp-armored" begin end body sample rc=0
    # ^ external NTFS refuses the mode change of mkdir -m 700 (Windows CI) => plain mkdir; gpg only warns about the permissions there
    mkdir -- "$pgp_home" || return 1
    chmod 700 -- "$pgp_home" || [ "$TEST_IS_WINDOWS" -eq 1 ] || return 1
    # ^ external Git for Windows' gpg is an MSYS program; a C:/ path from git_path is relative to it => GNUPGHOME keeps the shell's path
    GNUPGHOME="$pgp_home" gpg --batch --no-tty --pinentry-mode loopback --passphrase '' --quick-generate-key 'Bundle A test fixture' ed25519 sign 0 \
        > /dev/null 2>&1 &&
        GNUPGHOME="$pgp_home" gpg --batch --no-tty --pinentry-mode loopback --passphrase '' --armor --export-secret-keys >"$key" 2>/dev/null || rc=1
    GNUPGHOME="$pgp_home" gpgconf --kill gpg-agent >/dev/null 2>&1 || return 1
    [ "$rc" -eq 0 ] && [ -s "$key" ] || return 1
    begin="$(head -n 1 "$key")" && end="$(tail -n 1 "$key")" && body="$(sed '1d;$d' "$key")" || return 1
    sample="$(printf '%s\n' "$body" | awk 'NF { print; exit }')" || return 1
    [ -n "$sample" ] || return 1
    stage_file id.asc preface "$begin" "$end" || return 1
    commit_cap armor
    assert_passes_scanned armor
    stage_file id.asc preface "$begin" "$body" "$end" || return 1
    commit_cap pgp-body
    no_leak "$sample"
    assert_rc 1 "the staged PGP body is blocked with its armor"
    assert_row betterleaks private-key id.asc "armor from the staged blob" 2
}

test_real_putty_private_addition_recovers_header_but_public_edit_passes() {
    need_real_tools
    new_repo split_putty || return 1
    local header='PuTTY-User-Key-File-3: ssh-ed25519' meta='Encryption: none' public='Public-Lines: 1' private='Private-Lines: 2'
    stage_file id.ppk "$header" "$meta" "$public" publicsample "$private" firstprivate 'Private-MAC: sample' || return 1
    gitx commit -q --no-verify -m "synthetic header fixture" || return 1
    stage_file id.ppk "$header" "$meta" 'Public-Lines: 2' publicsample anotherpublic "$private" firstprivate 'Private-MAC: sample' || return 1
    commit_cap public-edit
    assert_passes_scanned public-edit
    stage_file id.ppk "$header" "$meta" 'Public-Lines: 2' publicsample anotherpublic "$private" firstprivate secondprivate 'Private-MAC: sample' || return 1
    commit_cap private-addition
    assert_rc 1 "adding a private body line restores the PuTTY header"
    assert_row betterleaks putty-private-key id.ppk "PuTTY header from the staged blob"
}

test_real_a_public_certificate_body_inside_its_frame_passes() {
    need_real_tools
    command -v ssh-keygen >/dev/null 2>&1 || skip_test "ssh-keygen not found"
    command -v openssl >/dev/null 2>&1 || skip_test "openssl not found"
    new_repo split_certificate || return 1
    local key="$SANDBOX/cert-key" cert="$SANDBOX/cert.pem" config="$SANDBOX/cert.cnf" begin end body
    ssh-keygen -q -t rsa -b 2048 -m PEM -N '' -f "$key" >/dev/null 2>&1 || return 1
    printf '%s\n' '[req]' 'prompt = no' 'distinguished_name = dn' '[dn]' 'CN = fixture' >"$config" || return 1
    openssl req -new -x509 -key "$key" -config "$config" -days 1 -out "$cert" >/dev/null 2>&1 || return 1
    begin="$(head -n 1 "$cert")" && end="$(tail -n 1 "$cert")" && body="$(sed '1d;$d' "$cert")" || return 1
    stage_file public.pem "$begin" "$end" || return 1
    commit_cap certificate-frame
    assert_passes_scanned certificate-frame
    stage_file public.pem "$begin" "$body" "$end" || return 1
    commit_cap certificate-body
    assert_passes_scanned certificate-body
}

test_real_credentials_in_added_and_renamed_paths_are_redacted() {
    need_real_tools
    new_repo secret_paths || return 1
    local key token empty_blob path='a-safe-name'
    key="$(fake_aws_key)" && token="$(fake_github_token)" || return 1
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then path=$'a-safe\nname'; fi
    empty_blob="$(gitx hash-object -w --stdin </dev/null)" || return 1
    gitx update-index --add --cacheinfo "100644,$empty_blob,$path" || return 1
    stage_file "keys/aws_access_key_id=$key" "token = \"$token\"" || return 1
    commit_cap add
    no_leak "$key"
    no_leak "$token"
    assert_rc 1 "the added path contains a key"
    assert_row betterleaks aws-access-key-id "paths of this commit" "second added path" 2
    assert_row betterleaks github-pat "content of a flagged path" "content finding also redacts its filename"
    gitx reset -q || return 1
    stage_file plain.txt harmless || return 1
    gitx commit -q --no-verify -m plain || return 1
    gitx mv plain.txt "token_$token.txt" || return 1
    commit_cap rename
    no_leak "$token"
    assert_rc 1 "the renamed path contains a token"
    assert_row betterleaks github-pat "paths of this commit" "rename destination" 1
}

test_real_exempt_paths_are_omitted_and_clean_renames_are_scanned() {
    need_real_tools
    new_repo exempt_paths || return 1
    local token
    token="$(fake_github_token)" || return 1
    stage_file .secret-scan-ignore 'fixture/** # synthetic test data' || return 1
    stage_file plain.txt harmless || return 1
    gitx commit -q --no-verify -m setup || return 1
    gitx mv plain.txt renamed.txt || return 1
    commit_cap rename
    assert_passes_scanned rename
    stage_file "fixture/$token.txt" harmless || return 1
    commit_cap exempt
    no_leak "$token"
    assert_rc 0 "the reviewed path exemption applies to the filename too"
}

run_file_tests
