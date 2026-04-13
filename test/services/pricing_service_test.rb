require "test_helper"

class Api::V1::PricingServiceTest < ActiveSupport::TestCase
  def setup
    @memory_store = ActiveSupport::Cache::MemoryStore.new
    @original_cache = Rails.cache

    @mock_body = {
      'rates' => [
        { 'period' => 'Summer', 'hotel' => 'FloatingPointResort', 'room' => 'SingletonRoom', 'rate' => '15000' }
      ]
    }.to_json
    @mock_response = OpenStruct.new(success?: true, body: @mock_body)
    @error_response = OpenStruct.new(success?: false, body: { 'error' => 'Rate not found' })
  end

  def teardown
    Rails.cache = @original_cache
  end

  def with_cache_enabled(&block)
    Rails.cache = @memory_store
    Api::V1::PricingService.stub(:cache_enabled?, true) do
      block.call
    end
  end

  test "cache hit returns cached value without calling API" do
    with_cache_enabled do
      api_call_count = 0
      counting_stub = ->(**_args) { api_call_count += 1; @mock_response }

      RateApiClient.stub(:get_rate, counting_stub) do
        service1 = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
        service1.run
        assert_equal '15000', service1.result
        assert_equal 1, api_call_count

        service2 = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
        service2.run
        assert_equal '15000', service2.result
        assert_equal 1, api_call_count
      end
    end
  end

  test "cache miss calls API and stores result" do
    with_cache_enabled do
      RateApiClient.stub(:get_rate, @mock_response) do
        service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
        service.run

        assert_equal '15000', service.result
        assert_equal '15000', Rails.cache.read('pricing/Summer/FloatingPointResort/SingletonRoom')
      end
    end
  end

  test "expired cache re-fetches from API" do
    with_cache_enabled do
      api_call_count = 0
      counting_stub = ->(**_args) { api_call_count += 1; @mock_response }

      RateApiClient.stub(:get_rate, counting_stub) do
        service1 = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
        service1.run
        assert_equal 1, api_call_count

        Rails.cache.delete('pricing/Summer/FloatingPointResort/SingletonRoom')

        service2 = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
        service2.run
        assert_equal 2, api_call_count
        assert_equal '15000', service2.result
      end
    end
  end

  test "API failure with cold cache returns error" do
    with_cache_enabled do
      RateApiClient.stub(:get_rate, @error_response) do
        service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
        service.run

        assert_not service.valid?
        assert_includes service.errors, 'Rate not found'
        assert_nil service.result
      end
    end
  end

  test "API timeout returns friendly error" do
    stub = -> (**_args) { raise Net::OpenTimeout, "execution expired" }

    RateApiClient.stub(:get_rate, stub) do
      service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
      service.run

      assert_not service.valid?
      assert_includes service.errors, "Rate API request timed out"
      assert_nil service.result
    end
  end

  test "API connection refused returns friendly error" do
    stub = -> (**_args) { raise Errno::ECONNREFUSED, "Connection refused" }

    RateApiClient.stub(:get_rate, stub) do
      service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
      service.run

      assert_not service.valid?
      assert_includes service.errors, "Rate API is currently unreachable"
      assert_nil service.result
    end
  end

  test "malformed API response returns friendly error" do
    mock_response = OpenStruct.new(success?: true, body: "not json")

    RateApiClient.stub(:get_rate, mock_response) do
      service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
      service.run

      assert_not service.valid?
      assert_includes service.errors, "Received invalid response from Rate API"
      assert_nil service.result
    end
  end

  test "rate not found in valid API response returns error" do
    empty_body = { 'rates' => [] }.to_json
    mock_response = OpenStruct.new(success?: true, body: empty_body)

    RateApiClient.stub(:get_rate, mock_response) do
      service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
      service.run

      assert_not service.valid?
      assert_includes service.errors, "Rate not available for the requested parameters"
      assert_nil service.result
    end
  end

  test "feature flag disabled skips cache entirely" do
    Rails.cache = @memory_store

    api_call_count = 0
    counting_stub = ->(**_args) { api_call_count += 1; @mock_response }

    Api::V1::PricingService.stub(:cache_enabled?, false) do
      RateApiClient.stub(:get_rate, counting_stub) do
        2.times do
          service = Api::V1::PricingService.new(period: 'Summer', hotel: 'FloatingPointResort', room: 'SingletonRoom')
          service.run
          assert_equal '15000', service.result
        end
        assert_equal 2, api_call_count

        assert_nil Rails.cache.read('pricing/Summer/FloatingPointResort/SingletonRoom')
      end
    end
  end
end
