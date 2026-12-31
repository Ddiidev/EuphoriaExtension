include std/unittest.e
include std/sequence.e as seq
include ../src/json.e as json

test_true("objects are tagged", json:is_obj(json:obj()))
test_true("arrays are tagged", json:is_arr(json:arr()))
test_true("the empty string is a string", json:is_string(""))
test_false("an atom is not a string", json:is_string(0))
test_false("an atom is not an object", json:is_obj(0))
test_false("an atom is not an array", json:is_arr(0))
test_false("arrays are not strings", json:is_string(json:arr({1, 2})))
test_false("objects are not strings", json:is_string(json:obj()))
test_false("null is not a string", json:is_string(json:NULL))
test_false("true is not a string", json:is_string(json:TRUE))
test_false("false is not a string", json:is_string(json:FALSE))
test_equal("empty object", "{}", json:encode(json:obj()))
test_equal("empty array", "[]", json:encode(json:arr()))
test_equal("empty string", "\"\"", json:encode(""))
test_equal("empty array items", {}, json:items(json:arr()))
test_equal("non-array items", {}, json:items(json:NULL))

sequence value = json:obj({"id", 0, "empty", "", "params", json:arr({json:NULL, json:TRUE,
    json:FALSE, json:obj({"text", "a\nb\tc\"\\"})})})
sequence encoded = "{\"id\":0,\"empty\":\"\",\"params\":[null,true,false,{\"text\":\"a\\nb\\tc\\\"\\\\\"}]}"
test_equal("nested encoding", encoded, json:encode(value))
test_equal("nested decoding", {1, value}, json:decode("\r\n " & encoded & "\t"))
test_equal("zero is a member", 0, json:get(value, "id", -1))
test_equal("missing member fallback", -1, json:get(value, "missing", -1))
test_equal("non-object fallback", -1, json:get(json:arr(), "missing", -1))
sequence duplicate_keys = json:decode("{\"k\":1,\"k\":2}")
test_equal("last duplicate key", 2, json:get(duplicate_keys[2], "k"))

sequence unicode = {'A', #C2, #A2, #E2, #82, #AC, #F0, #9F, #98, #80, #F4, #8F, #BF, #BF}
test_equal("escaped Unicode", {1, unicode}, json:decode("\"\\u0041\\u00a2\\u20AC\\uD83D\\uDE00\\uDBFF\\uDFFF\""))
test_equal("unescaped UTF-8", {1, unicode}, json:decode('"' & unicode & '"'))
test_equal("UTF-8 encoding", '"' & unicode & '"', json:encode(unicode))
test_equal("string escapes", {1, {0, 8, 9, 10, 12, 13, 31, '/', '\\', '"'}},
    json:decode("\"\\u0000\\b\\t\\n\\f\\r\\u001f\\/\\\\\\\"\""))
test_equal("control byte encoding", "\"\\u0000\\b\\t\\n\\f\\r\\u001F/\\\\\\\"\"",
    json:encode({0, 8, 9, 10, 12, 13, 31, '/', '\\', '"'}))

test_equal("numbers", {1, json:arr({0, -42, 12.5, 0.125, 1250, 1e-8})},
    json:decode("[0,-42,12.5,1.25E-1,1.25e+3,1e-8]"))
test_equal("integer encoding", "-42", json:encode(-42))
test_equal("fraction encoding", "12.5", json:encode(12.5))
test_equal("number normalization", {1, 12.5}, json:decode("0.000125e5"))
test_equal("zero with a large exponent", {1, 0}, json:decode("0e99999999999999999999999"))
sequence large_number = json:decode("1.7976931348623157e308")
test_true("large finite number", large_number[1] and large_number[2] / 1e308 > 1.79)
sequence small_number = json:decode("1e-300")
test_true("small positive number", small_number[1] and small_number[2] > 0)
ifdef BITS64 then
    test_equal("64-bit integer encoding", "9007199254740993", json:encode(9007199254740993))
    test_equal("64-bit integer decoding", {1, 9007199254740993}, json:decode("9007199254740993"))
end ifdef

sequence malformed = {"", " ", "[", "{", "-", "+1", "01", "-01", "1.", ".1", "1e", "1e-", "NaN",
    "1e9999999999999999999999999", "true false", "falsE", "nullx", "[1,]", "[1 2]",
    "{1:2}", "{\"a\":}", "{\"a\" 1}", "{\"a\":1,}", "{}x", "\"", "\"\\", "\"\\q\"", "\"\\u0x10\"",
    "\"\\uD800\"", "\"\\uDC00\"", "\"\\uD800\\u0000\"", "\"a\nb\"", '"' & {#C0, #80} & '"',
    '"' & {#E0, #80, #AF} & '"', '"' & {#ED, #A0, #80} & '"', '"' & {#F4, #90, #80, #80} & '"',
    '"' & {#F0, #9F, #98} & '"', {256}, repeat('[', 514) & repeat(']', 514)}
ifdef BITS64 then
    malformed = append(malformed, "9e4932")
elsedef
    malformed = append(malformed, "9e308")
end ifdef
for i = 1 to length(malformed) do
    sequence result = json:decode(malformed[i])
    test_equal(sprintf("malformed input %d is rejected", i), 0, result[1])
    test_true(sprintf("malformed input %d has an error", i), json:is_string(result[2]))
end for

sequence source = seq:join(repeat("constant name = \"test\"\n", 10000), "")
sequence data = repeat(0, 50000)
for i = 1 to length(data) do
    data[i] = remainder(i, 73)
end for
sequence large = json:obj({"text", source, "data", json:arr(data)})
test_true("large source and semantic tokens round trip", equal({1, large}, json:decode(json:encode(large))))

sequence original = json:obj({"count",1})
sequence updated = json:set(json:set(original,"count",2),"enabled",json:TRUE)
test_equal("insert and update keys", "{\"count\":2,\"enabled\":true}", json:encode(updated))
test_equal("update leaves original intact", 1, json:get(original,"count"))
test_report()
