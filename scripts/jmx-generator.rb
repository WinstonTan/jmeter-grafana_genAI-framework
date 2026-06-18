#!/usr/bin/env ruby
# frozen_string_literal: true

require 'yaml'
require 'fileutils'
require 'pathname'
require 'rexml/document'
require 'rexml/formatters/pretty'
require 'uri'

PROJECT_ROOT = File.expand_path('..', __dir__)
LISTENER_LABELS = {
  'debug' => { 'element' => 'ResultCollector', 'guiclass' => 'ViewResultsFullVisualizer', 'testclass' => 'ResultCollector', 'testname' => 'View Results Tree' },
  'summary' => { 'element' => 'ResultCollector', 'guiclass' => 'SummaryReport', 'testclass' => 'ResultCollector', 'testname' => 'Summary Report' },
  'aggregate' => { 'element' => 'ResultCollector', 'guiclass' => 'StatVisualizer', 'testclass' => 'ResultCollector', 'testname' => 'Aggregate Report' },
  'response_times' => { 'element' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'guiclass' => 'kg.apc.jmeter.vizualizers.ResponseTimesOverTimeGui', 'testclass' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'testname' => 'jp@gc - Response Times Over Time' },
  'active_threads' => { 'element' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'guiclass' => 'kg.apc.jmeter.vizualizers.ThreadsStateOverTimeGui', 'testclass' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'testname' => 'jp@gc - Active Threads Over Time' },
  'tps' => { 'element' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'guiclass' => 'kg.apc.jmeter.vizualizers.TransactionsPerSecondGui', 'testclass' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'testname' => 'jp@gc - Transactions per Second' },
  'response_codes' => { 'element' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'guiclass' => 'kg.apc.jmeter.vizualizers.ResponseCodesPerSecondGui', 'testclass' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'testname' => 'jp@gc - Response Codes per Second' },
  'synthesis' => { 'element' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'guiclass' => 'kg.apc.jmeter.vizualizers.SynthesisReportGui', 'testclass' => 'kg.apc.jmeter.vizualizers.CorrectedResultCollector', 'testname' => 'jp@gc - Synthesis Report' }
}.freeze

class GeneratorError < StandardError; end


def add_component(hash_tree, name, attrs = {})
  element = hash_tree.add_element(name, attrs)
  child_hash_tree = hash_tree.add_element('hashTree')
  [element, child_hash_tree]
end


def add_string_prop(parent, name, value)
  parent.add_element('stringProp', { 'name' => name }).text = value.to_s
end


def add_bool_prop(parent, name, value)
  parent.add_element('boolProp', { 'name' => name }).text = value ? 'true' : 'false'
end


def add_int_prop(parent, name, value)
  parent.add_element('intProp', { 'name' => name }).text = value.to_i.to_s
end


def add_long_prop(parent, name, value)
  parent.add_element('longProp', { 'name' => name }).text = value.to_i.to_s
end


def add_double_prop(parent, name, value)
  prop = parent.add_element('doubleProp')
  prop.add_element('name').text = name
  prop.add_element('value').text = value.to_f.to_s
  prop.add_element('savedValue').text = '0.0'
end


def add_float_prop(parent, name, value)
  prop = parent.add_element('FloatProperty')
  prop.add_element('name').text = name
  prop.add_element('value').text = value.to_f.to_s
  prop.add_element('savedValue').text = '0.0'
end


def read_yaml!(path)
  YAML.safe_load(File.read(path), permitted_classes: [], aliases: false)
rescue Errno::ENOENT
  raise GeneratorError, "Missing generated config: #{path}"
rescue Psych::Exception => e
  raise GeneratorError, "Invalid YAML in #{path}: #{e.message}"
end


def listener_save_config(parent)
  obj_prop = parent.add_element('objProp')
  obj_prop.add_element('name').text = 'saveConfig'
  value = obj_prop.add_element('value', { 'class' => 'SampleSaveConfiguration' })
  {
    'time' => true,
    'latency' => true,
    'timestamp' => true,
    'success' => true,
    'label' => true,
    'code' => true,
    'message' => true,
    'threadName' => true,
    'dataType' => true,
    'encoding' => false,
    'assertions' => true,
    'subresults' => true,
    'responseData' => false,
    'samplerData' => false,
    'xml' => false,
    'fieldNames' => true,
    'responseHeaders' => false,
    'requestHeaders' => false,
    'responseDataOnError' => false,
    'saveAssertionResultsFailureMessage' => true,
    'assertionsResultsToSave' => 0,
    'bytes' => true,
    'sentBytes' => true,
    'url' => true,
    'threadCounts' => true,
    'idleTime' => true,
    'connectTime' => true
  }.each do |key, val|
    value.add_element(key.to_s).text = val.to_s
  end
end


def add_test_plan_variables(test_plan, sut, scenario_id)
  element = test_plan.add_element('elementProp', {
                                    'name' => 'TestPlan.user_defined_variables',
                                    'elementType' => 'Arguments',
                                    'guiclass' => 'ArgumentsPanel',
                                    'testclass' => 'Arguments'
                                  })
  collection = element.add_element('collectionProp', { 'name' => 'Arguments.arguments' })

  {
    'BASE_URL' => URI(sut['base_url']).host,
    'PROTOCOL' => URI(sut['base_url']).scheme,
    'PORT' => (URI(sut['base_url']).port || 443).to_s,
    'SCENARIO_ID' => "${__P(scenario.id,#{scenario_id})}"
  }.each do |name, value|
    argument = collection.add_element('elementProp', { 'name' => name, 'elementType' => 'Argument' })
    add_string_prop(argument, 'Argument.name', name)
    add_string_prop(argument, 'Argument.value', value)
    add_string_prop(argument, 'Argument.metadata', '=')
  end
end


def add_http_defaults(hash_tree, sut)
  uri = URI(sut['base_url'])
  element, = add_component(hash_tree, 'ConfigTestElement', {
                             'guiclass' => 'HttpDefaultsGui',
                             'testclass' => 'ConfigTestElement',
                             'testname' => 'HTTP Request Defaults'
                           })
  add_int_prop(element, 'HTTPSampler.connect_timeout', 5000)
  add_int_prop(element, 'HTTPSampler.response_timeout', 10000)
  add_string_prop(element, 'HTTPSampler.domain', uri.host)
  add_string_prop(element, 'HTTPSampler.port', uri.port.to_s)
  add_string_prop(element, 'HTTPSampler.protocol', uri.scheme)
  add_string_prop(element, 'HTTPSampler.path', uri.path.empty? ? '/' : uri.path)
  args = element.add_element('elementProp', {
                               'name' => 'HTTPsampler.Arguments',
                               'elementType' => 'Arguments',
                               'guiclass' => 'HTTPArgumentsPanel',
                               'testclass' => 'Arguments',
                               'testname' => 'User Defined Variables'
                             })
  args.add_element('collectionProp', { 'name' => 'Arguments.arguments' })
  add_string_prop(element, 'HTTPSampler.implementation', '')
end


def add_thread_group(hash_tree, scenario_cfg)
  tg, tg_hash = add_component(hash_tree, 'kg.apc.jmeter.threads.UltimateThreadGroup', {
                                'guiclass' => 'kg.apc.jmeter.threads.UltimateThreadGroupGui',
                                'testclass' => 'kg.apc.jmeter.threads.UltimateThreadGroup',
                                'testname' => scenario_cfg.dig('thread_group', 'testname') || scenario_cfg['display_name'],
                                'enabled' => 'true'
                              })
  controller = tg.add_element('elementProp', {
                                'name' => 'ThreadGroup.main_controller',
                                'elementType' => 'LoopController',
                                'guiclass' => 'LoopControlPanel',
                                'testclass' => 'LoopController'
                              })
  add_int_prop(controller, 'LoopController.loops', -1)
  add_bool_prop(controller, 'LoopController.continue_forever', false)
  rows = tg.add_element('collectionProp', { 'name' => 'ultimatethreadgroupdata' })
  Array(scenario_cfg.dig('thread_group', 'rows')).each_with_index do |row, index|
    row_prop = rows.add_element('collectionProp', { 'name' => "row#{index + 1}" })
    add_string_prop(row_prop, row['threads'].to_s, row['threads'])
    add_string_prop(row_prop, row['initial_delay_s'].to_s, row['initial_delay_s'])
    add_string_prop(row_prop, row['startup_time_s'].to_s, row['startup_time_s'])
    add_string_prop(row_prop, row['hold_time_s'].to_s, row['hold_time_s'])
    add_string_prop(row_prop, row['shutdown_time_s'].to_s, row['shutdown_time_s'])
  end
  add_string_prop(tg, 'ThreadGroup.on_sample_error', 'continue')
  tg_hash
end


def add_header_manager(hash_tree)
  element, = add_component(hash_tree, 'HeaderManager', {
                             'guiclass' => 'HeaderPanel',
                             'testclass' => 'HeaderManager',
                             'testname' => 'HTTP Header Manager',
                             'enabled' => 'true'
                           })
  headers = element.add_element('collectionProp', { 'name' => 'HeaderManager.headers' })
  {
    'Content-Type' => 'application/json',
    'Accept' => 'application/json'
  }.each do |name, value|
    header = headers.add_element('elementProp', { 'name' => name, 'elementType' => 'Header' })
    add_string_prop(header, 'Header.name', name)
    add_string_prop(header, 'Header.value', value)
  end
end


def add_custom_header_manager(hash_tree, testname, headers)
  return if headers.nil? || headers.empty?

  element, = add_component(hash_tree, 'HeaderManager', {
                             'guiclass' => 'HeaderPanel',
                             'testclass' => 'HeaderManager',
                             'testname' => testname,
                             'enabled' => 'true'
                           })
  collection = element.add_element('collectionProp', { 'name' => 'HeaderManager.headers' })
  headers.each do |name, value|
    header = collection.add_element('elementProp', { 'name' => name, 'elementType' => 'Header' })
    add_string_prop(header, 'Header.name', name)
    add_string_prop(header, 'Header.value', value)
  end
end


def add_cookie_manager(hash_tree)
  element, = add_component(hash_tree, 'CookieManager', {
                             'guiclass' => 'CookiePanel',
                             'testclass' => 'CookieManager',
                             'testname' => 'HTTP Cookie Manager',
                             'enabled' => 'true'
                           })
  element.add_element('collectionProp', { 'name' => 'CookieManager.cookies' })
  add_bool_prop(element, 'CookieManager.clearEachIteration', false)
  add_bool_prop(element, 'CookieManager.controlledByThreadGroup', false)
end


def add_cache_manager(hash_tree)
  element, = add_component(hash_tree, 'CacheManager', {
                             'guiclass' => 'CacheManagerGui',
                             'testclass' => 'CacheManager',
                             'testname' => 'HTTP Cache Manager',
                             'enabled' => 'true'
                           })
  add_bool_prop(element, 'clearEachIteration', true)
  add_bool_prop(element, 'useExpires', true)
  add_bool_prop(element, 'CacheManager.controlledByThread', false)
end


def add_csv_data_set(hash_tree, data_source)
  element, = add_component(hash_tree, 'CSVDataSet', {
                             'guiclass' => 'TestBeanGUI',
                             'testclass' => 'CSVDataSet',
                             'testname' => data_source['testname'],
                             'enabled' => 'true'
                           })
  add_string_prop(element, 'filename', data_source['file'])
  add_string_prop(element, 'variableNames', data_source['variable_names'])
  add_string_prop(element, 'delimiter', data_source['delimiter'] || ',')
  add_bool_prop(element, 'quotedData', data_source['quoted_data'])
  add_bool_prop(element, 'recycle', data_source['recycle_on_eof'])
  add_bool_prop(element, 'stopThread', data_source['stop_thread_on_eof'])
  add_string_prop(element, 'shareMode', data_source['share_mode'] || 'shareMode.all')
  add_string_prop(element, 'fileEncoding', data_source['encoding'] || 'UTF-8')
  add_bool_prop(element, 'ignoreFirstLine', data_source['ignore_first_line'])
end


def http_arguments(parent, sampler_cfg)
  args = parent.add_element('elementProp', {
                              'name' => 'HTTPsampler.Arguments',
                              'elementType' => 'Arguments',
                              'guiclass' => 'HTTPArgumentsPanel',
                              'testclass' => 'Arguments',
                              'testname' => 'User Defined Variables'
                            })
  collection = args.add_element('collectionProp', { 'name' => 'Arguments.arguments' })

  if sampler_cfg['post_body_raw']
    payload = sampler_cfg.dig('payloads', sampler_cfg['current_profile']) || sampler_cfg.dig('payloads', 'baseline')
    argument = collection.add_element('elementProp', { 'name' => '', 'elementType' => 'HTTPArgument' })
    add_bool_prop(argument, 'HTTPArgument.always_encode', false)
    add_string_prop(argument, 'Argument.value', payload)
    add_string_prop(argument, 'Argument.metadata', '')
  else
    query_params = sampler_cfg['query_params'] || {}
    query_params.each do |name, value|
      argument = collection.add_element('elementProp', { 'name' => name, 'elementType' => 'HTTPArgument' })
      add_bool_prop(argument, 'HTTPArgument.always_encode', false)
      add_string_prop(argument, 'Argument.name', name)
      add_string_prop(argument, 'Argument.value', value)
      add_string_prop(argument, 'Argument.metadata', '=')
      add_bool_prop(argument, 'HTTPArgument.use_equals', true)
    end
  end
end


def add_response_assertion(hash_tree, tx_cfg, scenario_key)
  codes = if scenario_key == 'spike'
            tx_cfg.dig('assertions', 'response_codes', 'spike') || [200, 429, 503]
          else
            tx_cfg.dig('assertions', 'response_codes', 'normal') || [200]
          end

  element, = add_component(hash_tree, 'ResponseAssertion', {
                             'guiclass' => 'AssertionGui',
                             'testclass' => 'ResponseAssertion',
                             'testname' => codes.length == 1 ? "Assert #{codes.first}" : 'Assert allowed codes',
                             'enabled' => 'true'
                           })
  strings = element.add_element('collectionProp', { 'name' => 'Asserion.test_strings' })
  codes.each do |code|
    strings.add_element('stringProp', { 'name' => code.to_s }).text = code.to_s
  end
  add_string_prop(element, 'Assertion.test_field', 'Assertion.response_code')
  add_int_prop(element, 'Assertion.test_type', codes.length == 1 ? 16 : 34)
  add_bool_prop(element, 'Assertion.assume_success', false)
  add_string_prop(element, 'Assertion.custom_message', '')
end


def add_duration_assertion(hash_tree, tx_cfg, scenario_key)
  duration_ms = tx_cfg.dig('assertions', 'duration_ms', scenario_key) || tx_cfg.dig('assertions', 'duration_ms', 'baseline') || 3000
  element, = add_component(hash_tree, 'DurationAssertion', {
                             'guiclass' => 'DurationAssertionGui',
                             'testclass' => 'DurationAssertion',
                             'testname' => "Duration Assert #{duration_ms}ms",
                             'enabled' => 'true'
                           })
  add_string_prop(element, 'DurationAssertion.duration', duration_ms)
end


def add_json_post_processors(hash_tree, tx_cfg)
  Array(tx_cfg.dig('sampler', 'extractors')).each do |extractor|
    next unless extractor['type'] == 'json'

    element, = add_component(hash_tree, 'JSONPostProcessor', {
                               'guiclass' => 'JSONPostProcessorGui',
                               'testclass' => 'JSONPostProcessor',
                               'testname' => extractor['testname'] || "Extract #{extractor['variable']}"
                             })
    add_string_prop(element, 'JSONPostProcessor.referenceNames', extractor['variable'])
    add_string_prop(element, 'JSONPostProcessor.jsonPathExprs', extractor['json_path'])
    add_string_prop(element, 'JSONPostProcessor.match_numbers', extractor['match_no'] || 1)
    add_string_prop(element, 'JSONPostProcessor.defaultValues', extractor['default'] || '')
  end
end


def normalize_auth_config(raw_auth)
  auth = raw_auth.is_a?(Hash) ? raw_auth.dup : { 'type' => raw_auth }
  type = (auth['type'] || auth['mode'] || 'none').to_s.strip.downcase.gsub(/[_\s]+/, ' ')

  case type
  when '', 'none'
    { 'type' => 'none' }
  when 'basic'
    {
      'type' => 'basic',
      'username' => auth['username'] || '${__P(api.username,admin)}',
      'password' => auth['password'] || '${__P(api.password,password123)}'
    }
  when 'bearer'
    {
      'type' => 'bearer',
      'token' => auth['token'],
      'token_variable' => auth['token_variable']
    }.reject { |_key, value| value.nil? }
  when 'api key', 'api_key'
    {
      'type' => 'api_key',
      'header' => auth['header'] || 'X-API-Key',
      'value' => auth['value'] || '${__P(api.key,)}'
    }
  when 'basic & bearer', 'basic + bearer', 'basic and bearer', 'basic bearer', 'chained'
    {
      'type' => 'chained',
      'token_acquisition' => {
        'type' => auth.dig('token_acquisition', 'type') || 'basic',
        'endpoint' => auth.dig('token_acquisition', 'endpoint') || '/auth',
        'method' => auth.dig('token_acquisition', 'method') || 'POST',
        'username' => auth.dig('token_acquisition', 'username') || '${__P(api.username,admin)}',
        'password' => auth.dig('token_acquisition', 'password') || '${__P(api.password,password123)}',
        'extract' => {
          'from' => auth.dig('token_acquisition', 'extract', 'from') || 'json',
          'field' => auth.dig('token_acquisition', 'extract', 'field') || '$.token',
          'variable' => auth.dig('token_acquisition', 'extract', 'variable') || 'token'
        }
      },
      'request_auth' => {
        'type' => auth.dig('request_auth', 'type') || 'bearer',
        'token_variable' => auth.dig('request_auth', 'token_variable') || auth.dig('token_acquisition', 'extract', 'variable') || 'token',
        'token' => auth.dig('request_auth', 'token')
      }.reject { |_key, value| value.nil? }
    }
  when 'composite'
    {
      'type' => 'composite',
      'request_auth' => {
        'basic' => {
          'username' => auth.dig('request_auth', 'basic', 'username') || '${__P(api.username,admin)}',
          'password' => auth.dig('request_auth', 'basic', 'password') || '${__P(api.password,password123)}'
        },
        'bearer' => {
          'header' => auth.dig('request_auth', 'bearer', 'header') || 'X-Bearer-Token',
          'token' => auth.dig('request_auth', 'bearer', 'token') || '${__P(api.token,)}',
          'token_variable' => auth.dig('request_auth', 'bearer', 'token_variable')
        }.reject { |_key, value| value.nil? }
      }
    }
  else
    { 'type' => type.tr(' ', '_') }
  end
end


def basic_authorization_value(username, password)
  "Basic ${__base64Encode(#{username}:#{password})}"
end


def bearer_authorization_value(auth_cfg)
  return "Bearer ${#{auth_cfg['token_variable']}}" if auth_cfg['token_variable']
  return "Bearer #{auth_cfg['token']}" if auth_cfg['token']

  'Bearer ${__P(api.token,)}'
end


def auth_token_transaction?(tx_cfg, auth_cfg)
  return false unless auth_cfg['type'] == 'chained'

  sampler = tx_cfg['sampler'] || {}
  sampler['path'].to_s == auth_cfg.dig('token_acquisition', 'endpoint').to_s &&
    sampler['method'].to_s.upcase == auth_cfg.dig('token_acquisition', 'method').to_s.upcase
end


def add_auth_json_extractor(hash_tree, auth_cfg)
  extract_cfg = auth_cfg.dig('token_acquisition', 'extract') || {}
  return unless extract_cfg['from'].to_s == 'json'

  element, = add_component(hash_tree, 'JSONPostProcessor', {
                             'guiclass' => 'JSONPostProcessorGui',
                             'testclass' => 'JSONPostProcessor',
                             'testname' => "Extract #{extract_cfg['variable'] || 'token'}"
                           })
  add_string_prop(element, 'JSONPostProcessor.referenceNames', extract_cfg['variable'] || 'token')
  add_string_prop(element, 'JSONPostProcessor.jsonPathExprs', extract_cfg['field'] || '$.token')
  add_string_prop(element, 'JSONPostProcessor.match_numbers', 1)
  add_string_prop(element, 'JSONPostProcessor.defaultValues', '')
end


def add_auth_elements(hash_tree, tx_cfg, auth_cfg)
  case auth_cfg['type']
  when 'basic'
    add_custom_header_manager(hash_tree, 'Basic Auth Header', {
      'Authorization' => basic_authorization_value(auth_cfg['username'], auth_cfg['password'])
    })
  when 'bearer'
    add_custom_header_manager(hash_tree, 'Bearer Auth Header', {
      'Authorization' => bearer_authorization_value(auth_cfg)
    })
  when 'api_key'
    add_custom_header_manager(hash_tree, 'API Key Header', {
      auth_cfg['header'] => auth_cfg['value']
    })
  when 'composite'
    basic_cfg = auth_cfg.dig('request_auth', 'basic') || {}
    bearer_cfg = auth_cfg.dig('request_auth', 'bearer') || {}
    add_custom_header_manager(hash_tree, 'Composite Auth Headers', {
      'Authorization' => basic_authorization_value(basic_cfg['username'], basic_cfg['password']),
      (bearer_cfg['header'] || 'X-Bearer-Token') => bearer_authorization_value(bearer_cfg)
    })
  when 'chained'
    if auth_token_transaction?(tx_cfg, auth_cfg)
      if auth_cfg.dig('token_acquisition', 'type') == 'basic'
        add_custom_header_manager(hash_tree, 'Token Request Basic Auth', {
          'Authorization' => basic_authorization_value(auth_cfg.dig('token_acquisition', 'username'), auth_cfg.dig('token_acquisition', 'password'))
        })
      end
      add_auth_json_extractor(hash_tree, auth_cfg)
    else
      add_custom_header_manager(hash_tree, 'Bearer Auth Header', {
        'Authorization' => bearer_authorization_value(auth_cfg['request_auth'] || {})
      })
    end
  end
end


def add_uniform_timer(hash_tree, tx_cfg, scenario_key, think_time_profiles)
  timer_cfg = tx_cfg.dig('timers', scenario_key) || think_time_profiles[scenario_key] || think_time_profiles['baseline'] || { 'constant_ms' => 500, 'random_max_ms' => 1000 }
  element, = add_component(hash_tree, 'UniformRandomTimer', {
                             'guiclass' => 'UniformRandomTimerGui',
                             'testclass' => 'UniformRandomTimer',
                             'testname' => 'Think Time',
                             'enabled' => 'true'
                           })
  add_string_prop(element, 'ConstantTimer.delay', timer_cfg['constant_ms'])
  add_string_prop(element, 'RandomTimer.range', timer_cfg['random_max_ms'].to_f)
end


def add_transaction(hash_tree, tx_cfg, scenario_key, think_time_profiles, auth_cfg)
  controller, controller_hash = add_component(hash_tree, 'TransactionController', {
                                                'guiclass' => 'TransactionControllerGui',
                                                'testclass' => 'TransactionController',
                                                'testname' => tx_cfg['transaction_name'],
                                                'enabled' => 'true'
                                              })
  add_bool_prop(controller, 'TransactionController.parent', true)
  add_bool_prop(controller, 'TransactionController.includeTimers', false)

  sampler_cfg = tx_cfg['sampler'].dup
  sampler_cfg['current_profile'] = scenario_key
  sampler, sampler_hash = add_component(controller_hash, 'HTTPSamplerProxy', {
                                          'guiclass' => 'HttpTestSampleGui',
                                          'testclass' => 'HTTPSamplerProxy',
                                          'testname' => sampler_cfg['testname'],
                                          'enabled' => 'true'
                                        })
  http_arguments(sampler, sampler_cfg)
  add_string_prop(sampler, 'HTTPSampler.method', sampler_cfg['method'])
  add_string_prop(sampler, 'HTTPSampler.path', sampler_cfg['path'])
  add_bool_prop(sampler, 'HTTPSampler.follow_redirects', true)
  add_bool_prop(sampler, 'HTTPSampler.use_keepalive', true)
  add_bool_prop(sampler, 'HTTPSampler.postBodyRaw', sampler_cfg['post_body_raw'])

  add_auth_elements(sampler_hash, tx_cfg, auth_cfg)
  add_response_assertion(sampler_hash, tx_cfg, scenario_key)
  add_duration_assertion(sampler_hash, tx_cfg, scenario_key)
  add_json_post_processors(sampler_hash, tx_cfg)
  add_uniform_timer(sampler_hash, tx_cfg, scenario_key, think_time_profiles)
end


def active_transaction?(tx_cfg, scenario_id)
  scenarios = Array(tx_cfg['scenarios'])
  scenarios.empty? || scenarios.include?(scenario_id)
end


def add_prelude_transactions(hash_tree, transaction_map, prelude_ids, scenario_id, scenario_key, think_time_profiles, auth_cfg)
  prelude_ids.each do |tx_id|
    tx_cfg = transaction_map[tx_id]
    next if tx_cfg.nil? || !active_transaction?(tx_cfg, scenario_id)

    add_transaction(hash_tree, tx_cfg, scenario_key, think_time_profiles, auth_cfg)
  end
end


def add_group_transactions(hash_tree, traffic_group, tx_ids, transaction_map, scenario_id, scenario_key, think_time_profiles, auth_cfg)
  return if Array(tx_ids).empty?

  controller, controller_hash = add_component(hash_tree, 'ThroughputController', {
                                                'guiclass' => 'ThroughputControllerGui',
                                                'testclass' => 'ThroughputController',
                                                'testname' => traffic_group['testname'],
                                                'enabled' => 'true'
                                              })
  add_int_prop(controller, 'ThroughputController.style', 1)
  add_bool_prop(controller, 'ThroughputController.perThread', false)
  add_int_prop(controller, 'ThroughputController.maxThroughput', 1)
  add_float_prop(controller, 'ThroughputController.percentThroughput', traffic_group['percent'])

  Array(tx_ids).each do |tx_id|
    tx_cfg = transaction_map[tx_id]
    next if tx_cfg.nil? || !active_transaction?(tx_cfg, scenario_id)

    add_transaction(controller_hash, tx_cfg, scenario_key, think_time_profiles, auth_cfg)
  end
end


def add_listener(hash_tree, listener_key, listener_cfg, enabled)
  meta = LISTENER_LABELS[listener_key]
  return if meta.nil?

  element, = add_component(hash_tree, meta['element'], {
                             'guiclass' => meta['guiclass'],
                             'testclass' => meta['testclass'],
                             'testname' => meta['testname'],
                             'enabled' => enabled.to_s
                           })
  add_bool_prop(element, 'ResultCollector.error_logging', false)
  listener_save_config(element)
  add_string_prop(element, 'filename', listener_cfg['filename'])
  add_long_prop(element, 'interval_grouping', listener_cfg['interval_grouping_ms']) if listener_cfg['interval_grouping_ms']
  add_bool_prop(element, 'graph_aggregated', false) if %w[response_times active_threads tps response_codes synthesis].include?(listener_key)
  if %w[response_times active_threads tps response_codes synthesis].include?(listener_key)
    add_string_prop(element, 'include_sample_labels', '')
    add_string_prop(element, 'exclude_sample_labels', '')
    add_string_prop(element, 'start_offset', '')
    add_string_prop(element, 'end_offset', '')
    add_bool_prop(element, 'include_checkbox_state', false)
    add_bool_prop(element, 'exclude_checkbox_state', false)
  end
end


def add_backend_listener(hash_tree, cfg)
  return unless cfg && cfg['enabled']

  element, = add_component(hash_tree, 'BackendListener', {
                             'guiclass' => 'BackendListenerGui',
                             'testclass' => 'BackendListener',
                             'testname' => 'InfluxDB Backend Listener',
                             'enabled' => 'true'
                           })
  args = element.add_element('elementProp', { 'name' => 'arguments', 'elementType' => 'Arguments' })
  collection = args.add_element('collectionProp', { 'name' => 'Arguments.arguments' })
  cfg['arguments'].each do |name, value|
    arg = collection.add_element('elementProp', { 'name' => name, 'elementType' => 'Argument' })
    add_string_prop(arg, 'Argument.name', name)
    add_string_prop(arg, 'Argument.value', value)
    add_string_prop(arg, 'Argument.metadata', '=')
  end
  add_string_prop(element, 'classname', cfg['classname'])
end


def generate_csvs(config)
  Array(config.dig('runtime', 'data_sources')).each do |data_source|
    next unless data_source['type'] == 'csv'

    file_name = File.basename(data_source['file'])
    target = File.join(PROJECT_ROOT, 'test-data', file_name)
    values = Array(data_source['sample_values'])
    values = (1..10).map(&:to_s) if values.empty?
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, ([data_source['variable_names']] + values.map(&:to_s)).join("\n") + "\n")
  end
end


def generate_plan(config, scenario_id, scenario_cfg)
  runtime = config['runtime'] || {}
  auth_cfg = normalize_auth_config(config.dig('sut', 'auth') || { 'type' => 'none' })
  transaction_map = runtime['transactions'] || {}
  journeys = runtime['journeys'] || {}
  journey = journeys['standard_iteration'] || { 'prelude' => [], 'scenario_group_members' => {} }
  scenario_key = scenario_cfg['scenario_key']
  think_time_profiles = runtime['think_time_profiles'] || {}
  listener_defs = runtime['listeners'] || {}
  backend_cfg = runtime['backend_listener']
  traffic_groups = runtime['traffic_groups'] || []
  uri_output = File.join(PROJECT_ROOT, 'test-plans', scenario_cfg['output_file'])

  doc = REXML::Document.new
  doc << REXML::XMLDecl.new('1.0', 'UTF-8')
  root = doc.add_element('jmeterTestPlan', { 'version' => '1.2', 'properties' => '5.0', 'jmeter' => '5.6.3' })
  root_hash = root.add_element('hashTree')
  test_plan, test_plan_hash = add_component(root_hash, 'TestPlan', {
                                              'guiclass' => 'TestPlanGui',
                                              'testclass' => 'TestPlan',
                                              'testname' => "#{config.dig('sut', 'display_name') || config.dig('sut', 'id')} - #{scenario_cfg['display_name']}"
                                            })
  add_string_prop(test_plan, 'TestPlan.comments', scenario_cfg['objective'] || '')
  add_test_plan_variables(test_plan, config['sut'], scenario_id)
  add_bool_prop(test_plan, 'TestPlan.functional_mode', false)
  add_bool_prop(test_plan, 'TestPlan.serialize_threadgroups', false)

  add_http_defaults(test_plan_hash, config['sut'])
  tg_hash = add_thread_group(test_plan_hash, scenario_cfg)
  add_header_manager(tg_hash)
  add_cookie_manager(tg_hash)
  add_cache_manager(tg_hash)
  Array(runtime['data_sources']).each { |data_source| add_csv_data_set(tg_hash, data_source) }
  add_prelude_transactions(tg_hash, transaction_map, Array(journey['prelude']), scenario_id, scenario_key, think_time_profiles, auth_cfg)

  members = journey.dig('scenario_group_members', scenario_key) || {}
  traffic_groups.each do |traffic_group|
    add_group_transactions(tg_hash, traffic_group, members[traffic_group['id']], transaction_map, scenario_id, scenario_key, think_time_profiles, auth_cfg)
  end

  listener_defs.each do |listener_key, listener_cfg|
    enabled = scenario_cfg.dig('listeners', listener_key)
    enabled = listener_key == 'response_codes' ? scenario_id == 'TC-PERF-03' : true if enabled.nil?
    add_listener(test_plan_hash, listener_key, listener_cfg, enabled)
  end
  add_backend_listener(test_plan_hash, backend_cfg)

  FileUtils.mkdir_p(File.dirname(uri_output))
  formatter = REXML::Formatters::Pretty.new(2)
  formatter.compact = true
  File.open(uri_output, 'w') { |file| formatter.write(doc, file) }
  uri_output
end


def main(argv)
  config_path = argv[0]
  raise GeneratorError, 'Usage: scripts/jmx-generator.rb <generated.yml>' if config_path.nil? || config_path.strip.empty?

  config = read_yaml!(File.expand_path(config_path, PROJECT_ROOT))
  generate_csvs(config)
  outputs = []
  (config.dig('runtime', 'scenarios') || {}).each do |scenario_id, scenario_cfg|
    outputs << generate_plan(config, scenario_id, scenario_cfg)
  end
  outputs.each { |path| puts "Created #{Pathname.new(path).relative_path_from(Pathname.new(PROJECT_ROOT))}" }
rescue GeneratorError => e
  warn "ERROR: #{e.message}"
  exit 1
end

main(ARGV)
