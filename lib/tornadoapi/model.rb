# frozen_string_literal: true

module TornadoAPI
  # Base class of the response objects.
  #
  # Each subclass declares the fields documented for its endpoint. The JSON
  # object received from the API is kept as is, so a field added to the API
  # after this release stays readable with {#[]} and {#to_h}.
  class Model
    class << self
      # @return [Array<Symbol>] documented fields, in declaration order
      def attribute_names
        converters.keys
      end

      # @api private
      def converters
        @converters ||= superclass <= Model ? superclass.converters.dup : {}
      end

      private

      # Declares a documented field and its reader.
      #
      # @param name [Symbol] JSON field name
      # @param model [Class, nil] Model subclass used to wrap a JSON object
      # @param list [Boolean] the field is an array of `model` objects
      def attribute(name, model = nil, list: false)
        converters[name] = build_converter(model, list)
        define_method(name) { @values[name] }
      end

      def build_converter(model, list)
        return nil unless model

        if list
          ->(raw) { raw.is_a?(Array) ? raw.map { |item| item.is_a?(Hash) ? model.new(item) : item } : raw }
        else
          ->(raw) { raw.is_a?(Hash) ? model.new(raw) : raw }
        end
      end
    end

    # @param data [Hash] JSON object as returned by the API
    def initialize(data = {})
      raise TypeError, "#{self.class} expects a Hash, got #{data.class}" unless data.is_a?(Hash)

      @data = Model.deep_stringify(data)
      @values = {}
      self.class.converters.each do |name, converter|
        raw = @data[name.to_s]
        @values[name] = converter ? converter.call(raw) : raw
      end
    end

    # Reads any field of the JSON object, documented or not.
    #
    # @param key [String, Symbol]
    def [](key)
      @data[key.to_s]
    end

    # @return [Boolean] whether the JSON object contains this field
    def key?(key)
      @data.key?(key.to_s)
    end

    # @return [Hash{String => Object}] a copy of the JSON object, String keys
    def to_h
      Model.deep_dup(@data)
    end

    def ==(other)
      other.class == self.class && other.to_h == to_h
    end
    alias eql? ==

    def hash
      [self.class, @data].hash
    end

    def inspect
      fields = self.class.attribute_names.filter_map do |name|
        value = @values[name]
        "#{name}=#{value.inspect}" unless value.nil?
      end
      "#<#{self.class.name}#{fields.empty? ? '' : " #{fields.join(' ')}"}>"
    end
    alias to_s inspect

    # @api private
    def self.deep_stringify(value)
      case value
      when Hash then value.each_with_object({}) { |(k, v), out| out[k.to_s] = deep_stringify(v) }
      when Array then value.map { |v| deep_stringify(v) }
      else value
      end
    end

    # @api private
    def self.deep_dup(value)
      case value
      when Hash then value.each_with_object({}) { |(k, v), out| out[k.dup] = deep_dup(v) }
      when Array then value.map { |v| deep_dup(v) }
      when String then value.dup
      else value
      end
    end
  end
end
