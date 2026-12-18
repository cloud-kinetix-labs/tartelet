# frozen_string_literal: true

require 'minitest/autorun'
require 'socket'
require 'stringio'
require_relative '../lib'

class CITestCase < Minitest::Test
  GATE = "github.event_name != 'pull_request' || !contains(github.event.pull_request.labels.*.name, 'ci:local')"

  def setup
    @root = Dir.mktmpdir('ci-test-')
    FileUtils.mkdir_p(File.join(@root, '.github/workflows'))
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def list(steps:, not_mirrored: [], toolchain: [], runs_on: nil, pool: nil)
    CI::List.new({ 'steps' => steps, 'not_mirrored' => not_mirrored, 'toolchain' => toolchain, 'pr_gate' => GATE,
                   'runs_on' => runs_on, 'pool' => pool }, 'steps.yml')
  end

  def step(name, run = 'true', timeout = 1)
    { 'name' => name, 'run' => run, 'timeout_minutes' => timeout }
  end

  def workflow(file, jobs, trigger: "pull_request: {}\n  push: {}", runs_on: 'macos-15')
    body = +"name: W\non:\n  #{trigger}\njobs:\n"
    jobs.each do |id, (gate, runs, job_runs_on)|
      body << "  #{id}:\n"
      body << "    if: >-\n      #{gate}\n" if gate
      body << "    runs-on: #{job_runs_on || runs_on}\n    steps:\n      - uses: actions/checkout@v4\n"
      runs.each { |name, run| body << "      - name: #{name}\n        run: #{run}\n" }
    end
    File.write(File.join(@root, '.github/workflows', file), body)
  end
end

class ParityTest < CITestCase
  def test_covered_and_declared_steps_pass
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint'], ['Setup', 'brew install x']]],
                      'Test' => [GATE, [['Test', 'scripts/ci/run --only test']]] })
    l = list(steps: [step('lint'), step('test')], not_mirrored: [{ 'step' => 'a.yml › Lint › Setup', 'reason' => 'provisioning' }])
    assert_equal [], CI::Parity.check(@root, l)
  end

  def test_a_workflow_command_outside_the_list_fails_by_name
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint'], ['Sneak', 'make extra-check']]] })
    problems = CI::Parity.check(@root, list(steps: [step('lint')]))
    assert_equal ['a.yml › Lint › Sneak: workflow step is neither a `scripts/ci/run` call nor declared in not_mirrored'], problems
  end

  def test_a_runner_call_with_extra_commands_is_not_coverage
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint && make more']]] })
    problems = CI::Parity.check(@root, list(steps: [step('lint')]))
    assert_includes problems, 'a.yml › Lint › Lint: workflow step is neither a `scripts/ci/run` call nor declared in not_mirrored'
    assert_includes problems, 'list step lint runs in no pull_request workflow'
  end

  def amend(file, after, line)
    path = File.join(@root, '.github/workflows', file)
    File.write(path, File.read(path).sub(after, "#{after}#{line}\n"))
  end

  def test_a_runner_call_that_cannot_fail_its_job_fails_by_name
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']]] })
    amend('a.yml', "run: scripts/ci/run --only lint\n", '        continue-on-error: true')
    assert_equal ['a.yml › Lint › Lint: `continue-on-error` lets a failing runner call pass'],
                 CI::Parity.check(@root, list(steps: [step('lint')]))

    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']]] })
    amend('a.yml', "runs-on: macos-15\n", '    continue-on-error: ${{ true }}')
    assert_equal ['a.yml › Lint: `continue-on-error` lets a failing runner call pass'],
                 CI::Parity.check(@root, list(steps: [step('lint')]))

    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']]] })
    amend('a.yml', "run: scripts/ci/run --only lint\n", "        if: github.actor == 'nobody'")
    assert_equal ['a.yml › Lint › Lint: its own `if:` can skip the runner call'],
                 CI::Parity.check(@root, list(steps: [step('lint')]))

    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']]] })
    amend('a.yml', "run: scripts/ci/run --only lint\n", '        continue-on-error: false')
    assert_equal [], CI::Parity.check(@root, list(steps: [step('lint')]))
  end

  def test_a_declaration_for_a_removed_step_fails
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run']]] })
    l = list(steps: [step('lint')], not_mirrored: [{ 'step' => 'a.yml › Lint › Gone', 'reason' => 'was setup' }])
    assert_equal ['not_mirrored names a.yml › Lint › Gone, which is not a run: step of any pull_request workflow'],
                 CI::Parity.check(@root, l)
  end

  def test_a_list_step_no_workflow_runs_fails
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']]] })
    assert_equal ['list step test runs in no pull_request workflow'],
                 CI::Parity.check(@root, list(steps: [step('lint'), step('test')]))
  end

  def test_an_unknown_step_in_a_workflow_fails
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint,lnit']]] })
    assert_equal ['a.yml › Lint › Lint: runs unknown list step(s) lnit'], CI::Parity.check(@root, list(steps: [step('lint')]))
  end

  def test_a_pr_job_without_the_switch_fails
    workflow('a.yml', { 'Lint' => [nil, [['Lint', 'scripts/ci/run']]] })
    assert_equal ['a.yml › Lint: its `if:` is not the ci:local label-event gate (pr_gate in scripts/ci/steps.yml)'],
                 CI::Parity.check(@root, list(steps: [step('lint')]))
  end

  def test_a_pr_job_on_another_image_than_the_pinned_one_fails
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run']]] }, runs_on: 'macos-15')
    assert_equal ['a.yml › Lint: runs-on is "macos-15", the image carrying the pinned toolchain is "xcode-27" ' \
                  '(runs_on in scripts/ci/steps.yml)'],
                 CI::Parity.check(@root, list(steps: [step('lint')], runs_on: 'xcode-27'))
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run']]] }, runs_on: 'xcode-27')
    assert_equal [], CI::Parity.check(@root, list(steps: [step('lint')], runs_on: 'xcode-27'))
  end

  def test_the_routed_runs_on_keeps_the_label_and_same_repository_guards
    assert_equal "${{ fromJSON(github.event_name == 'pull_request' && " \
                 "contains(github.event.pull_request.labels.*.name, 'ci:local') && " \
                 'github.event.pull_request.head.repo.full_name == github.repository && ' \
                 "'[\"self-hosted\",\"local-pool\",\"macos\"]' || '\"xcode-27\"') }}",
                 CI.routed_runs_on(%w[self-hosted local-pool macos], 'xcode-27')
  end

  POOL = { 'labels' => %w[self-hosted pool], 'jobs' => %w[Lint] }.freeze

  def pool_list
    list(steps: [step('lint'), step('build')], runs_on: 'img', pool: POOL)
  end

  def routed(expression = CI.routed_runs_on(POOL['labels'], 'img'))
    ">-\n      #{expression}"
  end

  def test_a_routed_job_and_a_job_on_the_image_pass
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']], routed],
                      'SignedAppBuild' => [GATE, [['Build', 'scripts/ci/run --only build']], 'img'] })
    assert_equal [], CI::Parity.check(@root, pool_list)
  end

  def test_a_routed_job_that_loses_a_guard_fails_by_name
    want = CI.routed_runs_on(POOL['labels'], 'img')
    {
      'same-repository' => ' && github.event.pull_request.head.repo.full_name == github.repository',
      'label' => " && contains(github.event.pull_request.labels.*.name, 'ci:local')"
    }.each do |guard, clause|
      assert_includes want, clause, guard
      workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']], routed(want.sub(clause, ''))],
                        'Build' => [GATE, [['Build', 'scripts/ci/run --only build']], 'img'] })
      assert_equal ["a.yml › Lint: runs-on is not the ci:local pool routing (pool in scripts/ci/steps.yml): want #{want}"],
                   CI::Parity.check(@root, pool_list), "dropping the #{guard} clause"
    end
  end

  def test_a_routed_job_with_an_extra_clause_fails
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']],
                                   routed(CI.routed_runs_on(POOL['labels'], 'img').sub('fromJSON(', 'fromJSON(true || '))],
                      'Build' => [GATE, [['Build', 'scripts/ci/run --only build']], 'img'] })
    assert_equal 1, CI::Parity.check(@root, pool_list).grep(/Lint: runs-on is not the ci:local pool routing/).size
  end

  def test_a_job_outside_the_pool_may_not_use_the_pool
    [routed, '[self-hosted, pool]'].each do |runs_on|
      workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']], routed],
                        'SignedAppBuild' => [GATE, [['Build', 'scripts/ci/run --only build']], runs_on] })
      problems = CI::Parity.check(@root, pool_list)
      assert_equal 1, problems.size, problems.inspect
      assert_match(/\Aa\.yml › SignedAppBuild: runs-on is .*, the image carrying the pinned toolchain is "img"/, problems.first)
    end
  end

  def test_a_pool_job_no_workflow_has_fails
    workflow('a.yml', { 'Build' => [GATE, [['Build', 'scripts/ci/run']], 'img'] })
    assert_equal ['pool job Lint is no job of any pull_request workflow'], CI::Parity.check(@root, pool_list)
  end

  def test_the_signed_app_build_can_never_join_the_pool
    error = assert_raises(CI::Error) do
      list(steps: [step('a')], runs_on: 'img', pool: { 'labels' => ['x'], 'jobs' => %w[SignedAppBuild] })
    end
    assert_includes error.message, 'SignedAppBuild must never run on the pool'
  end

  def test_workflows_without_a_pull_request_trigger_are_ignored
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run']]] })
    workflow('release.yml', { 'Ship' => [nil, [['Ship', 'make release']]] }, trigger: 'workflow_dispatch: {}')
    assert_equal [], CI::Parity.check(@root, list(steps: [step('lint')]))
  end

  def test_a_pull_request_target_workflow_is_checked_like_a_pull_request_one
    workflow('a.yml', { 'Lint' => [GATE, [['Lint', 'scripts/ci/run --only lint']]] })
    workflow('target.yml', { 'Sneak' => [nil, [['Sneak', 'make extra-check']]] }, trigger: 'pull_request_target: {}')
    workflow('list.yml', { 'Other' => [nil, [['Other', 'scripts/ci/run --only lint']]] }, trigger: '[pull_request_target]')
    assert_equal ['list.yml › Other: its `if:` is not the ci:local label-event gate (pr_gate in scripts/ci/steps.yml)',
                  'target.yml › Sneak: its `if:` is not the ci:local label-event gate (pr_gate in scripts/ci/steps.yml)',
                  'target.yml › Sneak › Sneak: workflow step is neither a `scripts/ci/run` call nor declared in not_mirrored'],
                 CI::Parity.check(@root, list(steps: [step('lint')]))
  end

  def test_the_repository_workflows_match_the_repository_list
    root = File.expand_path('../../..', __dir__)
    assert_equal [], CI::Parity.check(root, CI::List.load(File.join(root, CI::LIST_PATH)))
  end
end

class RunnerTest < CITestCase
  def run_list(l, only: nil)
    results = File.join(@root, 'results.json')
    out = StringIO.new
    code = CI::Runner.new(l, root: @root, only: only, results: results, out: out, github: false).run
    [code, JSON.parse(File.read(results)), out.string]
  end

  def test_every_step_runs_after_a_failure_and_the_failure_keeps_its_tail
    l = list(steps: [step('first', 'echo one; exit 4'), step('second', 'echo two > second.txt')])
    code, results, = run_list(l)
    assert_equal 1, code
    assert_equal %w[fail pass], results['steps'].map { |s| s['status'] }
    assert_equal 4, results['steps'][0]['exit']
    assert_equal 'one', results['steps'][0]['tail']
    assert File.file?(File.join(@root, 'second.txt'))
  end

  def test_only_runs_the_named_steps_in_list_order
    l = list(steps: [step('a'), step('b'), step('c')])
    _, results, = run_list(l, only: %w[c a])
    assert_equal %w[a c], results['steps'].map { |s| s['name'] }
    assert_raises(CI::Error) { CI::Runner.new(l, root: @root, only: ['nope']) }
  end

  def test_an_empty_only_selects_nothing_and_is_an_error
    error = assert_raises(CI::Error) { CI::Runner.new(list(steps: [step('a')]), root: @root, only: []) }
    assert_includes error.message, 'gives no step name'
  end

  def test_a_step_past_its_limit_is_stopped_with_its_children
    l = list(steps: [step('slow', 'sleep 30 & sleep 30', 0.02)])
    started = CI.monotonic
    code, results, = run_list(l)
    assert_equal 1, code
    assert_equal 'timeout', results['steps'][0]['status']
    assert_operator CI.monotonic - started, :<, 15
  end

  def test_a_pinned_tool_mismatch_stops_before_any_step_and_names_the_tool
    tools = [{ 'name' => 'lint', 'pinned' => '1.2.3', 'version_command' => 'echo 1.2.4' },
             { 'name' => 'xcode', 'version_command' => 'echo Xcode 99', 'unpinned' => 'image default' }]
    l = list(steps: [step('lint', 'touch ran.txt').merge('tools' => %w[lint xcode])], toolchain: tools)
    code, results, out = run_list(l)
    assert_equal 3, code
    assert_equal ['lint: found 1.2.4, the workflows pin 1.2.3'], results['mismatches']
    assert_includes out, 'toolchain mismatch: lint'
    refute File.exist?(File.join(@root, 'ran.txt'))
  end

  def test_the_pinned_developer_dir_is_exported_to_the_version_check_and_the_steps_when_it_exists
    dir = File.join(@root, 'Xcode_9.9.app')
    FileUtils.mkdir_p(dir)
    tools = [{ 'name' => 'xc', 'pinned' => dir, 'version_command' => 'echo "$DEVELOPER_DIR"', 'developer_dir' => dir }]
    l = list(steps: [step('use', 'echo "$DEVELOPER_DIR" > seen.txt').merge('tools' => ['xc'])], toolchain: tools)
    code, results, out = run_list(l)
    assert_equal 0, code
    assert_equal dir, File.read(File.join(@root, 'seen.txt')).strip
    assert_includes out, "DEVELOPER_DIR #{dir}"
    assert_equal dir, results['toolchain'][0]['version']
  end

  def test_a_developer_dir_that_is_absent_leaves_the_selected_tool_to_the_version_check
    tools = [{ 'name' => 'xc', 'pinned' => 'Xcode 27.2', 'version_command' => 'echo Xcode 26.3',
               'developer_dir' => File.join(@root, 'not-installed') }]
    code, results, = run_list(list(steps: [step('use').merge('tools' => ['xc'])], toolchain: tools))
    assert_equal 3, code
    assert_equal ['xc: found Xcode 26.3, the workflows pin Xcode 27.2'], results['mismatches']
  end

  def test_toolchain_only_checks_the_pins_and_runs_no_step
    tools = [{ 'name' => 'lint', 'pinned' => '1.2.3', 'version_command' => 'echo 1.2.3' }]
    l = list(steps: [step('lint', 'touch ran.txt').merge('tools' => ['lint'])], toolchain: tools)
    results = File.join(@root, 'results.json')
    code = CI::Runner.new(l, root: @root, results: results, out: StringIO.new, github: false).run(toolchain_only: true)
    assert_equal 0, code
    refute File.exist?(File.join(@root, 'ran.txt'))
    assert_equal [], JSON.parse(File.read(results))['mismatches']
  end

  def test_a_missing_tool_a_step_needs_is_a_mismatch
    tools = [{ 'name' => 'gen', 'version_command' => 'definitely-not-a-command --version' }]
    l = list(steps: [step('build').merge('tools' => ['gen'])], toolchain: tools)
    code, results, = run_list(l)
    assert_equal 3, code
    assert_match(/\Agen: not available/, results['mismatches'].first)
  end
end

class SignoffTest < CITestCase
  HEAD = 'a' * 40
  BASE = 'b' * 40

  def results
    {
      'total_seconds' => 125.0,
      'steps' => [
        { 'name' => 'lint', 'status' => 'pass', 'seconds' => 3.0, 'timeout_minutes' => 10.0 },
        { 'name' => 'tests', 'status' => 'fail', 'seconds' => 122.0, 'timeout_minutes' => 45.0, 'tail' => 'XCTAssertEqual failed' }
      ],
      'toolchain' => [{ 'name' => 'swiftlint', 'version' => '0.65.1', 'pinned' => '0.65.1' },
                      { 'name' => 'xcode', 'version' => 'Xcode 27.2', 'unpinned' => 'image default' }]
    }
  end

  def test_the_comment_names_the_failure_shas_skips_toolchain_and_honour_footer
    l = list(steps: [step('lint'), step('tests')], not_mirrored: [{ 'step' => 'a.yml › J › Setup', 'reason' => 'provisioning' }])
    body = CI::Signoff.comment(pr: { 'baseRefName' => 'main' }, head: HEAD, base: BASE, results: results, list: l,
                               started: Time.utc(2026, 12, 17, 21, 3), macos: '27.2')
    assert body.start_with?(CI::Signoff::MARKER)
    assert_includes body, '## Local CI signoff: ❌ failed: tests'
    assert_includes body, "head `aaaaaaa` merged onto base `main` @ `bbbbbbb`"
    assert_includes body, '| `tests` | ❌ fail | 2m02s | 45m00s |'
    assert_includes body, "XCTAssertEqual failed\n````"
    assert_includes body, '- `a.yml › J › Setup`: provisioning'
    assert_includes body, '| xcode | Xcode 27.2 | not pinned: image default |'
    assert_includes body, 'Honour-based'
    assert_includes body, 'Ran on a local Mac (macOS 27.2)'
    refute_includes body.downcase, Socket.gethostname.split('.').first.downcase
  end

  def test_statuses_are_named_per_step_and_name_the_base
    failed = CI::Signoff.status(results['steps'][1], base: BASE)
    assert_equal({ 'state' => 'failure', 'context' => 'signoff/tests',
                   'description' => 'FAILED in 2m02s locally, merged onto base bbbbbbb' }, failed)
    assert_equal 'success', CI::Signoff.status(results['steps'][0], base: BASE)['state']
  end
end

class RefusalTest < Minitest::Test
  def test_a_clean_toolchain_report_is_not_refused
    assert_nil CI::Signoff.refusal('toolchain' => [], 'mismatches' => [])
  end

  def test_a_mismatch_is_refused_and_both_versions_are_named
    message = CI::Signoff.refusal('toolchain' => [], 'mismatches' => ['xcode: found Xcode 26.3, the workflows pin Xcode 27.2'])
    assert_includes message, 'refusing to sign off'
    assert_includes message, 'found Xcode 26.3, the workflows pin Xcode 27.2'
  end

  def test_a_run_that_reported_no_toolchain_is_refused
    refute_nil CI::Signoff.refusal({})
  end
end

class FailureExcerptTest < Minitest::Test
  def test_an_early_error_is_kept_when_later_output_passes
    log = "Testing A\nA.swift:30: error: XCTAssertEqual failed\n" + (1..100).map { |i| "Test #{i} passed\n" }.join
    excerpt = CI.failure_excerpt(log)
    assert excerpt.start_with?("1 error line(s):\nA.swift:30: error: XCTAssertEqual failed\n")
    assert excerpt.end_with?('Test 100 passed')
  end

  def test_errors_already_in_the_tail_are_not_repeated
    assert_equal "noise\nB.swift:1: error: boom", CI.failure_excerpt("noise\nB.swift:1: error: boom\n")
  end
end
