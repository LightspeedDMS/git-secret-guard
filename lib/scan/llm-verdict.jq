def integer:
    type == "number" and fabs <= 9007199254740991 and floor == .;

def fields($names):
    type == "object" and keys == $names;

def candidate($rules):
    (.file | type == "string" and length > 0 and (test("[\u0000-\u001f\u007f]") | not))
    and (.line | integer and . > 0)
    and (.rule as $rule | ($rule | type == "string") and ($rules | index($rule) != null))
    # ^ coupled a value may hold a tab = lib/scan/llm-payload.awk:wire keeps tab verbatim; #155
    and (.value | type == "string" and length > 0 and (test("[\u0000-\u0008\u000a-\u001f\u007f-\u009f]") | not));

def answer($rules):
    fields(["exceptions", "findings"])
    and (.findings | type == "array" and all(.[];
        fields(["file", "line", "rule", "value"]) and candidate($rules)))
    and (.exceptions | type == "array" and all(.[];
        fields(["accepted", "allow_line", "file", "kind", "line", "rule", "value"])
        and candidate($rules) and (.accepted | type == "boolean")
        and ((.kind == "marker" and .allow_line == null)
             or (.kind == "allow" and (.allow_line | integer)))));

def records:
    (.findings[] | [.file, .line, .rule, .value, "finding", "null", "false"]),
    (.exceptions[] | [.file, .line, .rule, .value, .kind, .allow_line, .accepted])
    | map(tostring) | join("\u0000") + "\u0000";

($catalogue | split("\n")[1:] | map(select(length > 0) | split("\t")[0])) as $rules
| if ($rules | length) == 0 then error("empty rule catalogue") else . end
# ^ hazard contains("\u0000") => true for every string on Ubuntu 22.04 jq 1.6; #143; test:test_no_jq_program_of_the_hook_calls_contains_or_inside
| if (explode | any(. == 0)) then null else try fromjson catch null end
| if answer($rules) and [tostream] == $events then records else "" | halt_error(10) end
