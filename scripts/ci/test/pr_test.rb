# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'socket'
require_relative '../lib'

# Runs the real scripts/ci/pr against a scratch git origin and a stubbed `gh` that logs every call, so nothing
# reaches GitHub. What it proves: a toolchain that is not the pinned one refuses before the PR is touched.
class PRSignoffGuardTest < Minitest::Test
  SOURCE = File.expand_path('..', __dir__)

  STEPS = <<~YAML
    toolchain:
      - name: fakecc
        pinned: "1.0"
        version_command: cat "$FAKECC_VERSION_FILE"
    steps:
      - name: one
        run: "true"
        timeout_minutes: 1
        tools: [fakecc]
      - name: two
        run: "true"
        timeout_minutes: 1
        tools: [fakecc]
  YAML

  GH_STUB = <<~'BASH'
    #!/bin/bash
    printf '%s\n' "$*" >> "$GH_LOG"
    case "$*" in
      "pr view 3 --json "*) echo "$GH_PR_JSON" ;;
      "run list "*) echo '[]' ;;
      "api --paginate "*) ;;
      "api -X POST repos/{owner}/{repo}/issues/3/comments "*|"api -X PATCH "*) cat >> "$GH_LOG.body"; echo '{"html_url":"https://example.test/c/1"}' ;;
      "api -X POST "*) echo '{}' ;;
    esac
    exit 0
  BASH

  def setup
    @tmp = Dir.mktmpdir('pr-guard-')
    @bin = File.join(@tmp, 'bin')
    @log = File.join(@tmp, 'gh.log')
    @version_file = File.join(@tmp, 'fakecc-version')
    FileUtils.mkdir_p(@bin)
    File.write(File.join(@bin, 'gh'), GH_STUB)
    FileUtils.chmod(0o755, File.join(@bin, 'gh'))
    @local = build_repos
  end

  def teardown
    FileUtils.rm_rf(@tmp)
  end

  def git(*args, chdir)
    out, err, status = Open3.capture3('git', '-c', 'user.name=t', '-c', 'user.email=t@localhost', *args, chdir: chdir)
    raise "git #{args.join(' ')}: #{err}" unless status.success?

    out.strip
  end

  def build_repos
    origin = File.join(@tmp, 'origin.git')
    seed = File.join(@tmp, 'seed')
    git('init', '--bare', '-b', 'main', origin, @tmp)
    git('init', '-b', 'main', seed, @tmp)
    FileUtils.mkdir_p(File.join(seed, 'scripts/ci'))
    %w[run pr lib.rb].each { |f| FileUtils.cp(File.join(SOURCE, f), File.join(seed, 'scripts/ci', f)) }
    File.write(File.join(seed, CI::LIST_PATH), STEPS)
    git('add', '-A', seed)
    git('commit', '-q', '-m', 'base', seed)
    git('remote', 'add', 'origin', origin, seed)
    git('push', '-q', 'origin', 'main', seed)
    git('switch', '-q', '-c', 'feature', seed)
    File.write(File.join(seed, 'feature.txt'), "feature\n")
    git('add', '-A', seed)
    git('commit', '-q', '-m', 'feature', seed)
    git('push', '-q', 'origin', 'feature', seed)
    @head = git('rev-parse', 'HEAD', seed)
    git('update-ref', 'refs/pull/3/head', @head, origin)
    local = File.join(@tmp, 'local')
    git('clone', '-q', origin, local, @tmp)
    local
  end

  def pr(version)
    File.write(@version_file, "#{version}\n")
    json = JSON.generate('number' => 3, 'url' => 'https://example.test/pull/3', 'state' => 'OPEN', 'headRefOid' => @head,
                         'headRefName' => 'feature', 'baseRefName' => 'main')
    env = { 'PATH' => "#{@bin}:#{ENV.fetch('PATH')}", 'GH_LOG' => @log, 'GH_PR_JSON' => json,
            'FAKECC_VERSION_FILE' => @version_file }
    out, err, status = Open3.capture3(env, RbConfig.ruby, File.join(@local, 'scripts/ci/pr'), '3', chdir: @local)
    [status.exitstatus, out, err]
  end

  def gh_calls
    File.file?(@log) ? File.read(@log).lines.map(&:strip) : []
  end

  def test_a_mismatched_toolchain_refuses_by_name_and_touches_nothing_on_the_pr
    code, out, err = pr('2.0')
    assert_equal 3, code, "stdout:\n#{out}\nstderr:\n#{err}"
    assert_includes out + err, 'fakecc: found 2.0, the workflows pin 1.0'
    assert_includes err, 'refusing to sign off'
    assert_equal [], gh_calls.reject { |c| c.start_with?('pr view 3 --json') },
                 'a refused signoff may only read the PR: no status or comment'
  end

  def test_a_refused_signoff_leaves_no_worktree_or_temporary_ref_behind
    pr('2.0')
    assert_equal 1, git('worktree', 'list', @local).lines.size
    assert_equal '', git('for-each-ref', 'refs/ci-local', @local)
  end

  def test_a_matched_toolchain_posts_one_status_per_step_and_one_comment_and_leaves_labels_and_runs_alone
    code, out, err = pr('1.0')
    assert_equal 0, code, "stdout:\n#{out}\nstderr:\n#{err}"
    calls = gh_calls
    assert_equal [], calls.grep(/label|\Arun /), 'the signoff must not label the PR (that routes it to the pool) or cancel runs'
    statuses = calls.grep(%r{\Aapi -X POST repos/\{owner\}/\{repo\}/statuses/#{@head} })
    assert_equal %w[signoff/one signoff/two], statuses.map { |c| c[%r{context=(\S+)}, 1] }
    assert(statuses.all? { |c| c.include?('state=success') })
    assert_equal 1, calls.grep(%r{\Aapi -X POST repos/\{owner\}/\{repo\}/issues/3/comments }).size
  end

  def test_what_a_signoff_posts_names_no_host
    pr('1.0')
    host = Socket.gethostname.split('.').first.downcase
    posted = (gh_calls + File.read("#{@log}.body").lines).join("\n").downcase
    assert_includes posted, 'ran on a local mac'
    refute_includes posted, host
    refute_includes posted, Dir.home.downcase
  end
end
