# frozen_string_literal: true

require "test_helper"

class SchemaTest < Test::Unit::TestCase
  def parse(schema, text) = SmartGraph::Schema.new(schema).parse(text)

  def refusal(schema, text) = assert_raise(SmartGraph::InvalidReplyError) { parse(schema, text) }

  def test_returns_the_parsed_value_with_symbol_keys
    assert_equal({ a: [{ b: 1 }] }, parse({}, '{"a":[{"b":1}]}'))
  end

  def test_a_reply_that_is_not_json_raises
    ["Sure!", "", "```json\n{}\n```"].each do |text|
      error = refusal({}, text)

      assert_match(/\Athe reply is not JSON: ./, error.message)
      assert_equal(text, error.text)
      assert_kind_of(JSON::ParserError, error.cause)
      assert_kind_of(SmartGraph::Error, error)
    end
  end

  def mismatch(schema, text) = refusal(schema, text).message.delete_prefix("the reply does not match the schema: ")

  def test_a_value_of_the_wrong_type_raises_with_its_path
    schema = { type: "object", properties: { address: { type: "object", properties: { city: { type: "string" } } } } }

    error = refusal(schema, '{"address":{"city":1}}')

    assert_equal("the reply does not match the schema: $.address.city has to be a string", error.message)
    assert_equal('{"address":{"city":1}}', error.text)
    assert_equal("$ has to be an object", mismatch(schema, "[]"))
  end

  def test_checks_every_type_and_a_list_of_types
    { "array" => "[]", "number" => "1.5", "boolean" => "false", "null" => "null", "object" => "{}",
      "string" => '""' }.each { |type, text| assert_nothing_raised { parse({ type: }, text) } }
    assert_equal("$ has to be an array", mismatch({ type: "array" }, "{}"))
    assert_equal("$ has to be a number", mismatch({ type: "number" }, "true"))
    assert_equal("$ has to be a boolean", mismatch({ type: "boolean" }, "0"))
    assert_equal("$ has to be null", mismatch({ type: "null" }, "false"))
    assert_nil(parse({ type: %w[string null] }, "null"))
    assert_equal("$ has to be a string or null", mismatch({ type: %w[string null] }, "1"))
  end

  def test_an_integer_is_a_number_without_a_fraction
    schema = { type: "integer" }

    assert_equal([1, 1.0], [parse(schema, "1"), parse(schema, "1.0")])
    ["1.5", "1e400", "true", '"1"'].each { |text| assert_equal("$ has to be an integer", mismatch(schema, text)) }
  end

  def test_checks_enum_and_const
    assert_equal("a", parse({ enum: %w[a b] }, '"a"'))
    assert_equal('$ has to be one of ["a","b"]', mismatch({ enum: %w[a b] }, '"c"'))
    assert_equal({ a: [1] }, parse({ const: { a: [1] } }, '{"a":[1]}'))
    assert_equal('$ has to be "a"', mismatch({ const: "a" }, '"b"'))
    assert_nil(parse({ const: nil }, "null"))
    assert_equal("$ has to be null", mismatch({ const: nil }, "false"))
  end

  def test_a_pattern_is_searched_and_its_anchors_are_the_ends_of_the_text
    lower = { pattern: "^[a-z]+$" }

    assert_equal("ok", parse(lower, '"ok"'))
    %W[ok\nBAD ok\n BAD\nok].each do |text|
      assert_equal("$ has to match the pattern ^[a-z]+$", mismatch(lower, JSON.generate(text)))
    end
    assert_equal("xaby", parse({ pattern: "ab" }, '"xaby"'))
    assert_equal("b", parse({ pattern: "^(?:a|b)$" }, '"b"'))
    assert_raise(SmartGraph::InvalidReplyError) { parse({ pattern: "^(?:a|b)$" }, JSON.generate("c\nb")) }
    assert_equal(1, parse({ pattern: "^a$" }, "1"))
  end

  def matching(pattern, *texts) = texts.select { |text| accepted?({ pattern: }, JSON.generate(text)) }

  def accepted?(schema, text)
    parse(schema, text)
    true
  rescue SmartGraph::InvalidReplyError
    false
  end

  def test_a_pattern_means_what_it_means_in_json_schema
    assert_equal(%w[abc a-c], matching("a.c", "abc", "a-c", "a\nc", "a\rc", "a\u2028c", "a\u2029c"))
    assert_equal(["$", "^", "."], matching("^[$^.]$", "$", "^", ".", "a"))
    assert_equal(["b"], matching("^[^$.]$", "b", "$", "."))
    assert_equal(["$5"], matching('^\$5$', "$5", "5"))
    assert_equal(["a.^"], matching('^a\.\^$', "a.^", "ab^"))
    assert_equal(["\\"], matching('^\\\\$', "\\", "a"))
    assert_equal(["["], matching("^[[]$", "[", "a"))
    assert_equal(["&", "a", "b"], matching("^[a&&b]$", "&", "a", "b", "c"))
    assert_equal(["]", "["], matching('^[\]\[]$', "]", "[", "\\"))
  end

  def test_a_required_key_has_to_be_there
    schema = { type: "object", properties: { a: {} }, required: %w[a b] }

    assert_equal({ a: nil, b: 1 }, parse(schema, '{"a":null,"b":1}'))
    assert_equal("$.b is required", mismatch(schema, '{"a":1}'))
    assert_equal("$.a is required", mismatch(schema, "{}"))
  end

  def test_additional_properties_are_refused_or_checked
    closed = { properties: { a: {} }, additionalProperties: false }
    typed = { properties: { a: {} }, additionalProperties: { type: "integer" } }

    assert_equal({ a: "x" }, parse(closed, '{"a":"x"}'))
    assert_equal("$.b is not allowed", mismatch(closed, '{"a":1,"b":2}'))
    assert_equal({ a: "x", b: 2 }, parse(typed, '{"a":"x","b":2}'))
    assert_equal("$.b has to be an integer", mismatch(typed, '{"b":"2"}'))
    assert_equal({ b: 2 }, parse({ additionalProperties: true }, '{"b":2}'))
  end

  def test_checks_the_items_of_an_array
    schema = { type: "object", properties: { items: { type: "array", items: { type: "string", pattern: "^a" } } } }

    assert_equal({ items: %w[a ab] }, parse(schema, '{"items":["a","ab"]}'))
    assert_equal("$.items[1] has to be a string", mismatch(schema, '{"items":["a",2,3]}'))
    assert_equal("$[0] has to match the pattern ^a", mismatch({ items: schema[:properties][:items][:items] }, '["b"]'))
  end

  def test_any_of_takes_one_of_the_schemas
    schema = { anyOf: [{ type: "null" }, { type: "string", pattern: "^a$" }] }

    assert_equal(["a", nil], [parse(schema, '"a"'), parse(schema, "null")])
    assert_equal("$ has to match one of anyOf", mismatch(schema, '"b"'))
  end

  def test_a_keyword_applies_only_to_the_values_it_is_about
    schema = { properties: { a: {} }, required: ["a"], additionalProperties: false,
               items: { type: "string" }, pattern: "^x" }

    assert_equal(1, parse(schema, "1"))
    assert_equal([1], parse(schema.except(:items), "[1]"))
    assert_equal({ a: 1 }, parse({ items: { type: "string" }, pattern: "x" }, '{"a":1}'))
  end

  def test_a_property_may_be_named_like_a_keyword
    schema = { properties: { type: { type: "string" }, minimum: { type: "integer" }, pattern: {}, items: {} },
               required: %w[type minimum] }

    assert_equal({ type: "a", minimum: 1, pattern: "[", items: 2 },
                 parse(schema, '{"type":"a","minimum":1,"pattern":"[","items":2}'))
    assert_equal("$.minimum has to be an integer", mismatch(schema, '{"type":"a","minimum":"1"}'))
  end

  def test_a_schema_may_have_string_keys_and_symbol_values
    schema = { "type" => :object, "properties" => { "role" => { type: :string, enum: %i[admin] } }, required: [:role] }

    assert_equal({ role: "admin" }, parse(schema, '{"role":"admin"}'))
    assert_equal('$.role has to be one of ["admin"]', mismatch(schema, '{"role":"x"}'))
  end

  def test_notes_are_accepted_and_not_checked
    notes = { title: "t", description: "d", default: 1, examples: [1], format: "email" }

    assert_equal("x", parse(notes.merge("$schema": "s", "$comment": "c"), '"x"'))
  end

  def refused(schema) = assert_raise(ArgumentError) { SmartGraph::Schema.new(schema) }.message

  def test_a_keyword_that_is_not_checked_is_refused
    [{ minimum: 1 }, { properties: { a: { minimum: 1 } } }, { items: { minimum: 1 } },
     { anyOf: [{ minimum: 1 }] }, { additionalProperties: { minimum: 1 } }].each do |schema|
      assert_equal("the schema has a keyword that is not supported: minimum", refused(schema))
    end
  end

  def test_an_unknown_type_is_refused
    ["strin", %w[string nil], [], 1].each do |type|
      assert_match("the schema has a value for type that is not valid", refused({ type: }))
    end
  end

  def test_a_keyword_with_a_value_of_the_wrong_shape_is_refused
    { properties: [[], 1, "a"], required: ["a", [1], {}], enum: [[], "a", {}], anyOf: [[], {}, "a"],
      pattern: [1, nil, ["a"]] }.each do |keyword, values|
      values.each do |value|
        assert_match("the schema has a value for #{keyword} that is not valid", refused({ keyword => value }))
      end
    end
  end

  def test_a_schema_that_is_not_a_hash_is_refused
    [nil, "object", [], { items: true }, { properties: { a: nil } }, { anyOf: [1] },
     { additionalProperties: nil }].each do |schema|
      assert_match("the schema has a subschema that is not a Hash", refused(schema))
    end
  end

  def test_a_pattern_that_is_not_a_regexp_is_refused
    ["(", "[a", "a{2,1}"].each do |pattern|
      assert_match("the schema has a value for pattern that is not valid", refused({ pattern: }))
    end
  end
end
