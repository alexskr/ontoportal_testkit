$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))

require "minitest/autorun"
require "ontoportal/testkit"

module Ontoportal
  module Testkit
    module EnvHelper
      # Sets the given variables (nil deletes one) for the block, then restores
      # the previous environment.
      def with_env(vars)
        previous = vars.keys.to_h { |key| [key, ENV[key]] }
        vars.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
        yield
      ensure
        previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      end
    end
  end
end
