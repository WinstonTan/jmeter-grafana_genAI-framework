#!/usr/bin/env ruby
# frozen_string_literal: true

require 'yaml'
require 'time'
require 'fileutils'
require 'pathname'
require 'json'
require 'open-uri'

# Generates layered SUT config artifacts.
# Commands:
#   migrate --sut-id <id> [--monolith <path>] [--base <path>] [--scenarios <path>] [--force]
#   build   --sut-id <id> [--base <path>] [--scenarios <path>] [--output <path>]

PROJECT_ROOT = File.expand_path('..', __dir__)
DEFAULTS = {
  'merge_precedence' => [
    'openapi_inference',
    'base_file',
    'scenario_overrides_file',
    'project_defaults',
    'derived_fields'
  ],
  'project_defaults' => {
    'analysis' => {
      'global_error_pct_default' => 1.0,
      'warn_error_pct_default' => 0.5
    },
    'traffic_groups' => [
      { 'id' => 'reads', 'testname' => '65% Read Operations', 'controller_type' => 'throughput', 'percent' => 65.0 },
      { 'id' => 'creates', 'testname' => '20% Create Operations', 'controller_type' => 'throughput', 'percent' => 20.0 },
      { 'id' => 'updates', 'testname' => '10% Update Operations', 'controller_type' => 'throughput', 'percent' => 10.0 },
      { 'id' => 'deletes', 'testname' => '5% Delete Operations', 'controller_type' => 'throughput', 'percent' => 5.0 }
    ]
  }
}.freeze
HTTP_METHOD_GROUP = {
  'GET' => 'reads',
  'HEAD' => 'reads',
  'OPTIONS' => 'reads',
  'POST' => 'creates',
  'PUT' => 'updates',
  'PATCH' => 'updates',
  'DELETE' => 'deletes'
}.freeze
SCENARIO_ORDER = %w[baseline load spike].freeze
SCENARIO_IDS = {
  'baseline' => 'TC-PERF-01',
  'load' => 'TC-PERF-02',
  'spike' => 'TC-PERF-03'
}.freeze

class CliError < StandardError; end


def parse_args(argv)
  raise CliError, 'Missing command: use migrate or build' if argv.empty?

  command = argv.shift
  options = {}
  until argv.empty?
    token = argv.shift
    case token
    when '--sut-id', '--monolith', '--base', '--scenarios', '--output'
      raise CliError, "Missing value for #{token}" if argv.empty?
      options[token.delete_prefix('--')] = argv.shift
    when '--force'
      options['force'] = true
    else
      raise CliError, "Unknown argument: #{token}"
    end
  end
  [command, options]
end


def abs_path(path)
  return nil if path.nil? || path.strip.empty?
  File.expand_path(path, PROJECT_ROOT)
end


def rel_path(path)
  Pathname.new(path).relative_path_from(Pathname.new(PROJECT_ROOT)).to_s
rescue StandardError
  path
end


def read_yaml!(path)
  YAML.safe_load(File.read(path), permitted_classes: [], aliases: false)
rescue Errno::ENOENT
  raise CliError, "File not found: #{path}"
rescue Psych::Exception => e
  raise CliError, "Invalid YAML in #{path}: #{e.message}"
end


def deep_merge(left, right)
  return left if right.nil?
  return right unless left.is_a?(Hash) && right.is_a?(Hash)

  merged = left.dup
  right.each do |key, value|
    merged[key] = if merged[key].is_a?(Hash) && value.is_a?(Hash)
                    deep_merge(merged[key], value)
                  else
                    value
                  end
  end
  merged
end


def deep_copy(value)
  case value
  when Hash
    value.each_with_object({}) { |(key, inner), acc| acc[key] = deep_copy(inner) }
  when Array
    value.map { |item| deep_copy(item) }
  else
    value
  end
end


def normalize_auth_mode(mode)
  normalized = mode.to_s.strip.downcase.gsub(/[_\s]+/, ' ')
  case normalized
  when '', 'none' then 'none'
  when 'basic' then 'basic'
  when 'bearer' then 'bearer'
  when 'api key', 'api_key' then 'api_key'
  when 'basic & bearer', 'basic + bearer', 'basic and bearer', 'basic bearer', 'chained' then 'chained'
  when 'composite' then 'composite'
  else normalized.tr(' ', '_')
  end
end


def normalize_auth_config(raw_auth)
  auth = raw_auth.is_a?(Hash) ? deep_copy(raw_auth) : { 'type' => raw_auth }
  mode = normalize_auth_mode(auth['mode'] || auth['type'] || 'none')

  case mode
  when 'chained'
    {
      'type' => 'chained',
      'token_acquisition' => deep_merge(
        {
          'type' => 'basic',
          'endpoint' => '/auth',
          'method' => 'POST',
          'username' => '${__P(api.username,admin)}',
          'password' => '${__P(api.password,password123)}',
          'extract' => {
            'from' => 'json',
            'field' => '$.token',
            'variable' => 'token'
          }
        },
        auth['token_acquisition'] || {}
      ),
      'request_auth' => deep_merge(
        {
          'type' => 'bearer',
          'token_variable' => 'token'
        },
        auth['request_auth'] || {}
      )
    }
  when 'composite'
    {
      'type' => 'composite',
      'request_auth' => {
        'basic' => deep_merge(
          {
            'username' => '${__P(api.username,admin)}',
            'password' => '${__P(api.password,password123)}'
          },
          auth.dig('request_auth', 'basic') || {}
        ),
        'bearer' => deep_merge(
          {
            'header' => 'X-Bearer-Token',
            'token' => '${__P(api.token,)}'
          },
          auth.dig('request_auth', 'bearer') || {}
        )
      }
    }
  when 'basic'
    {
      'type' => 'basic',
      'username' => auth['username'] || '${__P(api.username,admin)}',
      'password' => auth['password'] || '${__P(api.password,password123)}'
    }
  when 'bearer'
    {
      'type' => 'bearer',
      'token' => auth['token'] || '${__P(api.token,)}',
      'token_variable' => auth['token_variable']
    }.reject { |_key, value| value.nil? }
  when 'api_key'
    {
      'type' => 'api_key',
      'header' => auth['header'] || 'X-API-Key',
      'value' => auth['value'] || '${__P(api.key,)}'
    }
  else
    { 'type' => mode }
  end
end


def scenario_key_from_id(scenario_id)
  case scenario_id
  when 'TC-PERF-01' then 'baseline'
  when 'TC-PERF-02' then 'load'
  when 'TC-PERF-03' then 'spike'
  else scenario_id.downcase
  end
end


def titleize_token(token)
  token.to_s.split(/[^A-Za-z0-9]+/).reject(&:empty?).map { |part| part[0].upcase + part[1..] }.join('_')
end


def default_listeners
  {
    'debug' => { 'type' => 'view_results_tree', 'filename' => 'results/${SCENARIO_ID}/debug.jtl' },
    'summary' => { 'type' => 'summary_report', 'filename' => 'results/${SCENARIO_ID}/summary.csv' },
    'aggregate' => { 'type' => 'aggregate_report', 'filename' => 'results/${SCENARIO_ID}/aggregate.csv' },
    'response_times' => { 'type' => 'response_times_over_time', 'filename' => 'results/${SCENARIO_ID}/response-times.jtl', 'interval_grouping_ms' => 500 },
    'active_threads' => { 'type' => 'active_threads_over_time', 'filename' => 'results/${SCENARIO_ID}/active-threads.jtl', 'interval_grouping_ms' => 500 },
    'tps' => { 'type' => 'transactions_per_second', 'filename' => 'results/${SCENARIO_ID}/tps.jtl', 'interval_grouping_ms' => 1000 },
    'response_codes' => { 'type' => 'response_codes_per_second', 'filename' => 'results/${SCENARIO_ID}/response-codes.jtl', 'scenarios' => ['TC-PERF-03'] },
    'synthesis' => { 'type' => 'synthesis_report', 'filename' => 'results/${SCENARIO_ID}/synthesis.csv', 'interval_grouping_ms' => 500 }
  }
end


def default_backend_listener(sut_id)
  {
    'enabled' => true,
    'type' => 'influxdb',
    'classname' => 'org.apache.jmeter.visualizers.backend.influxdb.InfluxdbBackendListenerClient',
    'arguments' => {
      'influxdbMetricsSender' => 'org.apache.jmeter.visualizers.backend.influxdb.HttpMetricsSender',
      'influxdbUrl' => 'http://${__P(influxdb.host,localhost)}:8086/write?db=jmeter',
      'application' => "#{sut_id}-${SCENARIO_ID}",
      'measurement' => 'jmeter',
      'summaryOnly' => false,
      'samplersRegex' => '.*',
      'percentiles' => '90;95;99',
      'testTitle' => 'Test name',
      'eventTags' => ''
    }
  }
end


def default_duration_map(method)
  case method
  when 'GET', 'HEAD', 'OPTIONS'
    { 'baseline' => 2000, 'load' => 2000, 'spike' => 3000 }
  when 'POST', 'PUT', 'PATCH'
    { 'baseline' => 5000, 'load' => 5000, 'spike' => 5000 }
  when 'DELETE'
    { 'baseline' => 3000, 'load' => 3000, 'spike' => 3000 }
  else
    { 'baseline' => 3000, 'load' => 3000, 'spike' => 4000 }
  end
end


def default_sla_entry(method)
  case method
  when 'GET', 'HEAD', 'OPTIONS'
    { 'p90_ms' => 600, 'p99_ms' => 1200 }
  when 'POST', 'PUT', 'PATCH'
    { 'p90_ms' => 900, 'p99_ms' => 1800 }
  when 'DELETE'
    { 'p90_ms' => 600, 'p99_ms' => 1200 }
  else
    { 'p90_ms' => 800, 'p99_ms' => 1600 }
  end
end


def extract_base_from_monolith(monolith)
  {
    'version' => 1,
    'contract' => {
      'type' => 'sut-config-base',
      'purpose' => 'human-authored onboarding layer (minimal)'
    },
    'sut' => {
      'id' => monolith.dig('sut', 'id'),
      'display_name' => monolith.dig('sut', 'display_name') || monolith.dig('sut', 'name'),
      'kind' => monolith.dig('sut', 'kind') || 'rest-api',
      'base_url' => monolith.dig('sut', 'connection', 'base_url'),
      'openapi_url' => monolith.dig('sut', 'documentation', 'openapi_url'),
      'auth' => normalize_auth_config(monolith.dig('sut', 'auth') || { 'type' => 'none' })
    },
    'endpoint_scope' => {
      'include_tags' => ['pet', 'store', 'user'],
      'exclude_paths' => []
    },
    'defaults' => {
      'scenario_profiles' => {
        'baseline' => {
          'users' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-01', 'users') || 50,
          'ramp_up_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-01', 'ramp_up_s') || 5,
          'hold_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-01', 'hold_s') || 180,
          'ramp_down_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-01', 'ramp_down_s') || 5
        },
        'load' => {
          'users' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-02', 'users') || 100,
          'ramp_up_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-02', 'ramp_up_s') || 10,
          'hold_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-02', 'hold_s') || 180,
          'ramp_down_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-02', 'ramp_down_s') || 100
        },
        'spike' => {
          'base_users' => 100,
          'spike_users' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-03', 'spike_users') || 80,
          'spike_at_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-03', 'spike_at_s') || 90,
          'spike_hold_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-03', 'spike_hold_s') || 30,
          'ramp_up_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-03', 'ramp_up_s') || 10,
          'hold_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-03', 'hold_s') || 180,
          'ramp_down_s' => monolith.dig('analysis', 'scenario_meta', 'TC-PERF-03', 'ramp_down_s') || 100
        }
      },
      'think_time_profiles' => {
        'baseline' => { 'constant_ms' => 500, 'random_max_ms' => 1000 },
        'load' => { 'constant_ms' => 300, 'random_max_ms' => 700 },
        'spike' => { 'constant_ms' => 300, 'random_max_ms' => 700 }
      }
    },
    'analysis_defaults' => {
      'global_error_pct_default' => monolith.dig('analysis', 'global_error_pct_default') || 1.0,
      'warn_error_pct_default' => monolith.dig('analysis', 'warn_error_pct_default') || 0.5
    },
    'runner' => {
      'results_dir_template' => 'results/${SCENARIO_ID}',
      'report_dir_template' => 'reports/${SCENARIO_ID}',
      'jmx_output_template' => 'test-plans/${scenario.output_file}'
    }
  }
end


def default_output_file(sut_id, scenario_id, scenario_key, profile)
  count = profile['users'] || profile['base_users'] || 50
  suffix = case scenario_key
           when 'baseline' then "baseline_#{count}users"
           when 'load' then "load_#{count}users"
           when 'spike' then "spike_#{count}users"
           else scenario_key
           end
  return "#{scenario_id}_#{suffix}.jmx" if sut_id == 'petstore'
  "#{sut_id}_#{scenario_id}_#{suffix}.jmx"
end


def normalize_output_file(sut_id, scenario_id, scenario_key, scenario_cfg, profile)
  output_file = scenario_cfg['output_file']
  return default_output_file(sut_id, scenario_id, scenario_key, profile) if output_file.nil? || output_file.strip.empty?
  return output_file if sut_id == 'petstore'
  return output_file if output_file.start_with?("#{sut_id}_")
  "#{sut_id}_#{output_file}"
end


def extract_scenarios_from_monolith(monolith)
  sut_id = monolith.dig('sut', 'id') || 'sut'
  monolith_scenarios = monolith['scenarios'] || {}
  mapped = {}
  monolith_scenarios.each do |scenario_id, body|
    scenario_key = body['key'] || scenario_key_from_id(scenario_id)
    profile = monolith.dig('analysis', 'scenario_meta', scenario_id) || {}
    mapped[scenario_id] = {
      'scenario_key' => scenario_key,
      'display_name' => body['display_name'],
      'output_file' => normalize_output_file(sut_id, scenario_id, scenario_key, body, profile),
      'objective' => body['objective'],
      'thread_group_rows' => body.dig('thread_group', 'rows') || [],
      'listeners' => body['listeners'] || {},
      'overrides' => { 'spike_policy' => body['spike_policy'] }.reject { |_k, v| v.nil? }
    }
  end
  {
    'version' => 1,
    'contract' => {
      'type' => 'sut-config-scenarios',
      'purpose' => 'optional scenario overrides layer'
    },
    'scenarios' => mapped
  }
end


def derive_thread_rows(profile, scenario_key)
  if scenario_key == 'spike'
    [
      {
        'threads' => profile['base_users'] || 100,
        'initial_delay_s' => 0,
        'startup_time_s' => profile['ramp_up_s'] || 10,
        'hold_time_s' => profile['hold_s'] || 180,
        'shutdown_time_s' => profile['ramp_down_s'] || 100
      },
      {
        'threads' => profile['spike_users'] || 80,
        'initial_delay_s' => profile['spike_at_s'] || 90,
        'startup_time_s' => 5,
        'hold_time_s' => profile['spike_hold_s'] || 30,
        'shutdown_time_s' => 5
      }
    ]
  else
    [
      {
        'threads' => profile['users'] || 50,
        'initial_delay_s' => 0,
        'startup_time_s' => profile['ramp_up_s'] || 5,
        'hold_time_s' => profile['hold_s'] || 180,
        'shutdown_time_s' => profile['ramp_down_s'] || 5
      }
    ]
  end
end


def default_scenarios_from_profiles(sut_id, profiles)
  SCENARIO_IDS.each_with_object({}) do |(scenario_key, scenario_id), acc|
    profile = profiles[scenario_key] || {}
    acc[scenario_id] = {
      'scenario_key' => scenario_key,
      'display_name' => "#{scenario_id} #{scenario_key.capitalize}",
      'output_file' => default_output_file(sut_id, scenario_id, scenario_key, profile),
      'objective' => "#{scenario_key.capitalize} scenario",
      'thread_group_rows' => derive_thread_rows(profile, scenario_key),
      'listeners' => {
        'summary' => true,
        'aggregate' => true,
        'response_times' => true,
        'active_threads' => true,
        'tps' => true,
        'synthesis' => true,
        'response_codes' => scenario_key == 'spike'
      },
      'overrides' => {}
    }
  end
end


def fetch_openapi_spec(url_or_path)
  raise CliError, 'Cannot infer runtime model without sut.openapi_url in the base config' if url_or_path.nil? || url_or_path.strip.empty?
  raw = if url_or_path =~ %r{^https?://}i
          URI.open(url_or_path, &:read)
        else
          File.read(abs_path(url_or_path))
        end
  JSON.parse(raw)
rescue JSON::ParserError
  YAML.safe_load(raw, permitted_classes: [], aliases: true) || {}
rescue Errno::ENOENT => e
  raise CliError, e.message
rescue StandardError => e
  raise CliError, "Unable to load OpenAPI spec '#{url_or_path}': #{e.message}"
end


def resolve_schema(spec, schema)
  return {} unless schema.is_a?(Hash)
  return schema unless schema['$ref']
  path = schema['$ref'].sub(%r{^#/}, '').split('/')
  resolved = path.reduce(spec) { |acc, key| acc.is_a?(Hash) ? acc[key] : nil }
  resolved.is_a?(Hash) ? resolve_schema(spec, resolved) : {}
end


def sample_scalar_for_schema(schema, field_name = nil)
  return schema['example'] if schema.is_a?(Hash) && schema.key?('example')
  return schema['enum'].first if schema.is_a?(Hash) && schema['enum'].is_a?(Array) && !schema['enum'].empty?

  schema ||= {}
  case schema['type']
  when 'integer', 'number'
    field_name&.downcase&.end_with?('id') ? '${' + field_name + '}' : 1
  when 'boolean'
    false
  else
    if schema['format'] == 'date-time'
      '2026-01-01T00:00:00.000Z'
    elsif schema['format'] == 'uuid'
      '11111111-1111-1111-1111-111111111111'
    elsif field_name&.downcase&.end_with?('id')
      '${' + field_name + '}'
    else
      "sample-#{field_name || 'value'}"
    end
  end
end


def sample_value_for_schema(schema, field_name = nil)
  schema ||= {}
  return schema['example'] if schema.key?('example')

  if schema['type'] == 'object' || schema.key?('properties')
    (schema['properties'] || {}).each_with_object({}) do |(name, child), acc|
      acc[name] = sample_value_for_schema(child, name)
    end
  elsif schema['type'] == 'array'
    [sample_value_for_schema(schema['items'] || {}, field_name)]
  else
    sample_scalar_for_schema(schema, field_name)
  end
end


def json_literal(value, indent = 0)
  pad = ' ' * indent
  case value
  when Hash
    return '{}' if value.empty?
    inner = value.map { |key, nested| %(#{' ' * (indent + 2)}"#{key}": #{json_literal(nested, indent + 2)}) }.join(",\n")
    "{\n#{inner}\n#{pad}}"
  when Array
    return '[]' if value.empty?
    "[#{value.map { |item| json_literal(item, indent + 2) }.join(', ')}]"
  when String
    value.match?(/^\$\{.+\}$/) ? value : JSON.generate(value)
  when Numeric, TrueClass, FalseClass
    value.to_json
  when NilClass
    'null'
  else
    JSON.generate(value.to_s)
  end
end


def parameter_sample_values(parameter)
  schema = parameter['schema'] || parameter
  schema = resolve_schema({}, schema) if schema['$ref']
  example = parameter['example'] || schema['example']
  return Array(example) if example
  return schema['enum'].first(10) if schema['enum'].is_a?(Array) && !schema['enum'].empty?
  return (1..10).to_a if %w[integer number].include?(schema['type'])
  (1..10).map { |index| "sample-#{index}" }
end


def infer_data_sources(spec, sut_id)
  sources = {}
  (spec['paths'] || {}).each_value do |operations|
    next unless operations.is_a?(Hash)
    operations.each_value do |operation|
      next unless operation.is_a?(Hash)
      Array(operation['parameters']).select { |param| param['in'] == 'path' }.each do |parameter|
        name = parameter['name']
        next if name.nil? || sources.key?(name)
        sources[name] = {
          'id' => "#{name}_data",
          'testname' => "CSV #{name}",
          'type' => 'csv',
          'file' => "../test-data/#{sut_id}_#{name}.csv",
          'variable_names' => name,
          'delimiter' => ',',
          'quoted_data' => false,
          'recycle_on_eof' => true,
          'stop_thread_on_eof' => false,
          'share_mode' => 'shareMode.all',
          'encoding' => 'UTF-8',
          'ignore_first_line' => false,
          'sample_values' => parameter_sample_values(parameter)
        }
      end
    end
  end
  sources.values
end


def split_query_variants(parameters)
  query_parameters = parameters.select { |param| param['in'] == 'query' }
  enum_param = query_parameters.find do |param|
    schema = param['schema'] || param
    schema['enum'].is_a?(Array) && schema['enum'].length.between?(2, 3)
  end
  return [{ 'query_params' => {}, 'suffix' => nil }] unless enum_param
  enum_param['enum'] ||= enum_param.dig('schema', 'enum') || []
  enum_param['enum'].map do |value|
    { 'query_params' => { enum_param['name'] => value }, 'suffix' => titleize_token(value) }
  end
end


def request_body_example(spec, operation)
  if operation['requestBody'].is_a?(Hash)
    content = operation['requestBody']['content'] || {}
    _type, media = content.find { |name, _cfg| name.include?('json') } || content.first
    return nil if media.nil?
    example = media['example']
    example ||= media['examples'].values.first['value'] if media['examples'].is_a?(Hash) && !media['examples'].empty?
    schema = resolve_schema(spec, media['schema'] || {})
    example ||= sample_value_for_schema(schema)
    return example
  end

  body_param = Array(operation['parameters']).find { |param| param['in'] == 'body' }
  return nil if body_param.nil?
  schema = resolve_schema(spec, body_param['schema'] || {})
  body_param['example'] || sample_value_for_schema(schema)
end


def transaction_name_for(path, method, operation, suffix = nil)
  base = operation['operationId'] || titleize_token(path)
  name = titleize_token(base)
  name += "_#{suffix}" if suffix
  "TX_#{method}_#{name}"
end


def infer_runtime_model(base)
  spec = fetch_openapi_spec(base.dig('sut', 'openapi_url'))
  sut_id = base.dig('sut', 'id') || 'sut'
  think_time_profiles = deep_copy(base.dig('defaults', 'think_time_profiles') || {})
  data_sources = infer_data_sources(spec, sut_id)
  data_source_map = data_sources.each_with_object({}) { |entry, acc| acc[entry['variable_names']] = entry['id'] }
  transactions = {}
  baseline_sla = {}

  (spec['paths'] || {}).each do |path, operations|
    next unless operations.is_a?(Hash)
    next if Array(base.dig('endpoint_scope', 'exclude_paths')).include?(path)

    operations.each do |method, operation|
      method_up = method.to_s.upcase
      next unless HTTP_METHOD_GROUP.key?(method_up)
      next unless operation.is_a?(Hash)

      include_tags = Array(base.dig('endpoint_scope', 'include_tags')).reject(&:nil?)
      tags = Array(operation['tags'])
      next if include_tags.any? && tags.any? && (tags & include_tags).empty?

      parameters = Array(operation['parameters'])
      path_params = parameters.select { |param| param['in'] == 'path' }.map { |param| param['name'] }
      variants = split_query_variants(parameters)
      body_example = request_body_example(spec, operation)

      variants.each do |variant|
        transaction_name = transaction_name_for(path, method_up, operation, variant['suffix'])
        key = transaction_name.downcase.gsub(/[^a-z0-9]+/, '_').gsub(/^_|_$/, '')
        sampler = {
          'testname' => "#{method_up} #{path}#{variant['query_params'].empty? ? '' : '?' + variant['query_params'].map { |name, value| "#{name}=#{value}" }.join('&')}",
          'method' => method_up,
          'path' => path.gsub(/\{([^}]+)\}/, '${\1}'),
          'data_dependencies' => path_params.map { |name| data_source_map[name] }.compact
        }
        sampler['query_params'] = variant['query_params'] unless variant['query_params'].empty?
        if body_example
          payload = body_example.is_a?(String) ? body_example : json_literal(body_example)
          sampler['post_body_raw'] = true
          sampler['payloads'] = { 'baseline' => payload, 'load' => payload, 'spike' => payload }
        end

        transaction = {
          'transaction_name' => transaction_name,
          'group' => HTTP_METHOD_GROUP[method_up],
          'sampler' => sampler,
          'assertions' => {
            'response_codes' => {
              'normal' => [200, 201, 202, 204],
              'spike' => [200, 201, 202, 204, 429, 503]
            },
            'duration_ms' => default_duration_map(method_up)
          },
          'timers' => deep_copy(think_time_profiles)
        }
        if transaction_name.match?(/Login|Auth|Token/) || path.match?(%r{/login|/auth|/token}i)
          transaction['always_run_before_groups'] = true
        end
        transactions[key] = transaction
        baseline_sla[transaction_name] = default_sla_entry(method_up)
      end
    end
  end

  {
    'data_sources' => data_sources,
    'listeners' => default_listeners,
    'backend_listener' => default_backend_listener(sut_id),
    'traffic_groups' => DEFAULTS['project_defaults']['traffic_groups'],
    'transactions' => transactions,
    'journeys' => build_journeys_from_transactions(transactions),
    'analysis' => {
      'sla' => {
        'TC-PERF-01' => {
          'type' => 'per_transaction',
          'global_error_pct' => 1.0,
          'warn_error_pct' => 0.5,
          'transactions' => baseline_sla
        },
        'TC-PERF-02' => {
          'type' => 'aggregate',
          'global_error_pct' => 1.0,
          'warn_error_pct' => 0.5,
          'avg_ms' => 800,
          'p99_ms' => 2500,
          'min_tps' => 18.0
        },
        'TC-PERF-03' => {
          'type' => 'spike',
          'global_error_pct' => 5.0,
          'warn_error_pct' => 1.0,
          'p99_ms' => 4500
        }
      }
    }
  }
end


def build_journeys_from_transactions(transactions)
  prelude = []
  grouped = SCENARIO_ORDER.each_with_object({}) do |scenario_key, acc|
    acc[scenario_key] = DEFAULTS['project_defaults']['traffic_groups'].each_with_object({}) do |group_cfg, inner|
      inner[group_cfg['id']] = []
    end
  end

  transactions.each do |key, cfg|
    if cfg['always_run_before_groups']
      prelude << key
      next
    end
    group = cfg['group'] || HTTP_METHOD_GROUP[cfg.dig('sampler', 'method').to_s.upcase] || 'reads'
    target_scenarios = Array(cfg['scenarios'])
    target_scenarios = SCENARIO_IDS.values if target_scenarios.empty?
    target_scenarios.each do |scenario_id|
      grouped[scenario_key_from_id(scenario_id)][group] << key
    end
  end

  {
    'standard_iteration' => {
      'prelude' => prelude,
      'scenario_group_members' => grouped
    }
  }
end


def extract_runtime_from_monolith(monolith)
  {
    'data_sources' => monolith['data_sources'] || [],
    'listeners' => monolith['listeners'] || default_listeners,
    'backend_listener' => monolith['backend_listener'] || default_backend_listener(monolith.dig('sut', 'id') || 'sut'),
    'traffic_groups' => monolith['traffic_groups'] || DEFAULTS['project_defaults']['traffic_groups'],
    'transactions' => monolith['transactions'] || {},
    'journeys' => monolith['journeys'] || build_journeys_from_transactions(monolith['transactions'] || {}),
    'analysis' => monolith['analysis'] || {}
  }
end


def build_analysis(base, resolved_scenarios, runtime_model)
  scenario_meta = resolved_scenarios.each_with_object({}) do |(scenario_id, cfg), acc|
    profile = cfg['resolved_profile'] || {}
    entry = {
      'name' => cfg['display_name'],
      'objective' => cfg['objective'],
      'ramp_up_s' => profile['ramp_up_s'],
      'hold_s' => profile['hold_s'],
      'ramp_down_s' => profile['ramp_down_s']
    }.compact
    if cfg['scenario_key'] == 'spike'
      entry['users'] = (profile['base_users'] || 100) + (profile['spike_users'] || 0)
      entry['base_users'] = profile['base_users'] || 100
      entry['spike_users'] = profile['spike_users'] || 80
      entry['spike_at_s'] = profile['spike_at_s'] || 90
      entry['spike_hold_s'] = profile['spike_hold_s'] || 30
      entry['total_s'] = (profile['ramp_up_s'] || 0) + (profile['hold_s'] || 0) + (profile['ramp_down_s'] || 0) + (profile['spike_hold_s'] || 0)
    else
      entry['users'] = profile['users']
      entry['total_s'] = (profile['ramp_up_s'] || 0) + (profile['hold_s'] || 0) + (profile['ramp_down_s'] || 0)
    end
    acc[scenario_id] = entry
  end

  {
    'global_error_pct_default' => base.dig('analysis_defaults', 'global_error_pct_default') || 1.0,
    'warn_error_pct_default' => base.dig('analysis_defaults', 'warn_error_pct_default') || 0.5,
    'scenario_meta' => deep_merge(runtime_model.dig('analysis', 'scenario_meta') || {}, scenario_meta),
    'sla' => runtime_model.dig('analysis', 'sla') || {}
  }
end


def build_generated(base, scenarios_file, runtime_model, base_path:, scenarios_path:, output_path:)
  sut_id = base.dig('sut', 'id') || 'sut'
  profiles = base.dig('defaults', 'scenario_profiles') || {}
  think_time_profiles = deep_copy(base.dig('defaults', 'think_time_profiles') || {})
  input_scenarios = scenarios_file['scenarios']
  input_scenarios = default_scenarios_from_profiles(sut_id, profiles) if input_scenarios.nil? || input_scenarios.empty?
  resolved_scenarios = {}
  warnings = []

  input_scenarios.each do |scenario_id, scenario_cfg|
    scenario_key = scenario_cfg['scenario_key'] || scenario_key_from_id(scenario_id)
    profile = profiles[scenario_key] || {}
    warnings << "No base profile found for scenario_key='#{scenario_key}' used by #{scenario_id}" if profile.empty?
    resolved_profile = deep_merge(profile, scenario_cfg['overrides'] || {})
    rows = scenario_cfg['thread_group_rows']
    rows = derive_thread_rows(resolved_profile, scenario_key) if rows.nil? || rows.empty?

    resolved_scenarios[scenario_id] = {
      'scenario_key' => scenario_key,
      'display_name' => scenario_cfg['display_name'],
      'output_file' => normalize_output_file(sut_id, scenario_id, scenario_key, scenario_cfg, resolved_profile),
      'objective' => scenario_cfg['objective'],
      'thread_group' => {
        'type' => 'ultimate',
        'testname' => scenario_cfg.dig('thread_group', 'testname') || scenario_cfg['display_name'],
        'rows' => rows
      },
      'listeners' => scenario_cfg['listeners'] || {},
      'resolved_profile' => resolved_profile
    }
  end

  {
    'version' => 1,
    'contract' => {
      'type' => 'sut-config-generated',
      'generated_at_utc' => Time.now.utc.iso8601,
      'source_files' => {
        'base' => base_path,
        'scenarios' => scenarios_path
      },
      'merge_precedence' => DEFAULTS['merge_precedence'],
      'notes' => [
        'This file is machine-generated. Edit *.base.yml and *.scenarios.yml instead.',
        'OpenAPI inference runs when no richer legacy monolithic contract is available for the SUT.'
      ],
      'warnings' => warnings
    },
    'sut' => deep_merge(deep_copy(base['sut'] || {}), { 'auth' => normalize_auth_config(base.dig('sut', 'auth') || { 'type' => 'none' }) }),
    'endpoint_scope' => deep_copy(base['endpoint_scope'] || {}),
    'runner' => deep_copy(base['runner'] || {}),
    'analysis_defaults' => deep_merge(DEFAULTS['project_defaults']['analysis'], base['analysis_defaults'] || {}),
    'analysis' => build_analysis(base, resolved_scenarios, runtime_model),
    'runtime' => {
      'think_time_profiles' => think_time_profiles,
      'data_sources' => deep_copy(runtime_model['data_sources'] || []),
      'listeners' => deep_copy(runtime_model['listeners'] || default_listeners),
      'backend_listener' => deep_copy(runtime_model['backend_listener'] || default_backend_listener(sut_id)),
      'traffic_groups' => deep_copy(runtime_model['traffic_groups'] || DEFAULTS['project_defaults']['traffic_groups']),
      'transactions' => deep_copy(runtime_model['transactions'] || {}),
      'journeys' => deep_copy(runtime_model['journeys'] || build_journeys_from_transactions(runtime_model['transactions'] || {})),
      'scenarios' => resolved_scenarios
    },
    'output' => {
      'path' => output_path
    }
  }
end


def runtime_model_for_sut(sut_id, base)
  legacy_path = abs_path("sut-configs/#{sut_id}.yml")
  return extract_runtime_from_monolith(read_yaml!(legacy_path)) if File.exist?(legacy_path)
  infer_runtime_model(base)
end


def run_migrate(options)
  sut_id = options['sut-id']
  raise CliError, '--sut-id is required' if sut_id.nil? || sut_id.strip.empty?
  monolith = abs_path(options['monolith'] || "sut-configs/#{sut_id}.yml")
  base_path = abs_path(options['base'] || "sut-configs/#{sut_id}.base.yml")
  scenarios_path = abs_path(options['scenarios'] || "sut-configs/#{sut_id}.scenarios.yml")
  monolith_yaml = read_yaml!(monolith)
  write_yaml!(base_path, extract_base_from_monolith(monolith_yaml), force: options['force'])
  write_yaml!(scenarios_path, extract_scenarios_from_monolith(monolith_yaml), force: options['force'])
  puts "Created #{rel_path(base_path)}"
  puts "Created #{rel_path(scenarios_path)}"
end


def write_yaml!(path, hash, force: false)
  raise CliError, "Refusing to overwrite existing file without --force: #{path}" if File.exist?(path) && !force
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, YAML.dump(deep_copy(hash)))
end


def run_build(options)
  sut_id = options['sut-id']
  raise CliError, '--sut-id is required' if sut_id.nil? || sut_id.strip.empty?
  base_path = abs_path(options['base'] || "sut-configs/#{sut_id}.base.yml")
  scenarios_path = abs_path(options['scenarios'] || "sut-configs/#{sut_id}.scenarios.yml")
  output_path = abs_path(options['output'] || "sut-configs/#{sut_id}.generated.yml")
  base_yaml = read_yaml!(base_path)
  scenarios_yaml = File.exist?(scenarios_path) ? read_yaml!(scenarios_path) : { 'scenarios' => {} }
  runtime_model = runtime_model_for_sut(sut_id, base_yaml)
  generated = build_generated(base_yaml, scenarios_yaml, runtime_model, base_path: rel_path(base_path), scenarios_path: rel_path(scenarios_path), output_path: rel_path(output_path))
  FileUtils.mkdir_p(File.dirname(output_path))
  File.write(output_path, YAML.dump(deep_copy(generated)))
  puts "Created #{rel_path(output_path)}"
end


def main(argv)
  command, options = parse_args(argv)
  case command
  when 'migrate' then run_migrate(options)
  when 'build' then run_build(options)
  else
    raise CliError, "Unknown command: #{command}. Use migrate or build"
  end
rescue CliError => e
  warn "ERROR: #{e.message}"
  warn 'Usage:'
  warn '  scripts/sut-config-gen.rb migrate --sut-id <id> [--monolith <path>] [--base <path>] [--scenarios <path>] [--force]'
  warn '  scripts/sut-config-gen.rb build   --sut-id <id> [--base <path>] [--scenarios <path>] [--output <path>]'
  exit 1
end

main(ARGV)
