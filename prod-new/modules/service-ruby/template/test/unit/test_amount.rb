# frozen_string_literal: true

# verifies: units_ledger/amount_exactness

require 'test_helper'

class TestAmount < Minitest::Test
  A = Svc::Core::Amount
  G = PropCheck::Generators

  def test_parses_whole_and_fractional_amounts
    assert_equal 1234, A.parse('12.34')
    assert_equal 1250, A.parse('12.5')
    assert_equal 700, A.parse('7')
  end

  def test_refuses_what_is_not_a_positive_decimal
    ['', '0', '0.00', '-1', '1.234', '01', '1e3', ' 1', "1\n", '1,5', '.5', 'NaN'].each do |bad|
      assert_raises(Svc::Core::InvalidAmount, bad.inspect) { A.parse(bad) }
    end
  end

  def test_format_refuses_a_negative_amount
    assert_raises(Svc::Core::InvalidAmount) { A.to_text(-1) }
  end

  def test_format_then_parse_is_the_identity
    PropCheck.forall(G.choose(1..(10**15))) { |minor| assert_equal minor, A.parse(A.to_text(minor)) }
  end
end
