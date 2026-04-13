module Api::V1
  class PricingService < BaseService
    CACHE_TTL = ENV.fetch('RATE_CACHE_TTL', 300).to_i.seconds

    def initialize(period:, hotel:, room:)
      @period = period
      @hotel = hotel
      @room = room

      Rails.logger.info("pricing.service_initialized cache_ttl=#{CACHE_TTL}s")
    end

    def self.cache_enabled?
      ENV['ENABLE_RATE_CACHE'] == 'true'
    end

    def run
      if cache_enabled?
        cached = Rails.cache.read(cache_key)

        if cached
          Rails.logger.info("pricing.cache_hit key=#{cache_key}")
          @result = cached
          return
        end

        Rails.logger.info("pricing.cache_miss key=#{cache_key}")
      end

      fetch_from_api
    end

    private

    def fetch_from_api
      start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      rate = RateApiClient.get_rate(period: @period, hotel: @hotel, room: @room)

      duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time) * 1000).round
      Rails.logger.info("pricing.api_call key=#{cache_key} duration_ms=#{duration_ms}")

      if rate.success?
        parsed_rate = JSON.parse(rate.body)
        value = parsed_rate['rates'].detect { |r| r['period'] == @period && r['hotel'] == @hotel && r['room'] == @room }&.dig('rate')

        if value.nil?
          Rails.logger.warn("pricing.rate_not_found key=#{cache_key}")
          errors << "Rate not available for the requested parameters"
          return
        end

        if cache_enabled?
          Rails.cache.write(cache_key, value, expires_in: CACHE_TTL)
          Rails.logger.info("pricing.cache_write key=#{cache_key} value=#{value}")
        end

        @result = value
      else
        Rails.logger.warn("pricing.api_error key=#{cache_key} status=#{rate.code rescue 'unknown'} body=#{rate.body}")
        errors << rate.body['error']
      end
    rescue Net::OpenTimeout, Net::ReadTimeout => e
      Rails.logger.error("pricing.api_timeout key=#{cache_key} error=#{e.class}: #{e.message}")
      errors << "Rate API request timed out"
    rescue Errno::ECONNREFUSED, SocketError => e
      Rails.logger.error("pricing.api_connection_error key=#{cache_key} error=#{e.class}: #{e.message}")
      errors << "Rate API is currently unreachable"
    rescue JSON::ParserError => e
      Rails.logger.error("pricing.api_parse_error key=#{cache_key} error=#{e.message}")
      errors << "Received invalid response from Rate API"
    end

    def cache_key
      @cache_key ||= "pricing/#{@period}/#{@hotel}/#{@room}"
    end

    def cache_enabled?
      self.class.cache_enabled?
    end
  end
end
