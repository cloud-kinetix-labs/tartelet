# frozen_string_literal: true

# Shared by scripts/ci/run (GitHub and local) and scripts/ci/pr (local PR signoff).
# Plain Ruby stdlib, compatible with macOS's /usr/bin/ruby 2.6 and current Homebrew Ruby.
require 'yaml'
require 'json'
require 'digest'
require 'fileutils'
require 'tmpdir'
require 'set'

module CI
  LIST_PATH = 'scripts/ci/steps.yml'
  WORKFLOWS_GLOB = '.github/workflows/*.{yml,yaml}'
  BASH = ['/bin/bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c'].freeze
  TAIL_LINES = 40

  class Error < StandardError; end

  LABEL = 'ci:local'

  # The `runs-on` of a PR job that may use the self-hosted pool. A `pull_request` run uses the workflow file from the
  # PR itself, so this guard only keeps maintainers' own workflows honest; what stops a fork PR from naming the pool
  # outright is the repository's setting that makes outside contributors' runs wait for approval.
  def self.routed_runs_on(pool_labels, image)
    "${{ fromJSON(github.event_name == 'pull_request' && " \
      "contains(github.event.pull_request.labels.*.name, '#{LABEL}') && " \
      'github.event.pull_request.head.repo.full_name == github.repository && ' \
      "'#{JSON.generate(pool_labels)}' || '#{JSON.generate(image)}') }}"
  end

  Step = Struct.new(:name, :run, :timeout_minutes, :tools)
  Tool = Struct.new(:name, :pinned, :version_command, :install, :unpinned, :developer_dir)

  class List
    attr_reader :path, :steps, :tools, :not_mirrored, :pr_gate, :runs_on, :pool_labels, :pool_jobs

    def self.load(path)
      raise Error, "no step list at #{path}" unless File.file?(path)

      new(YAML.safe_load(File.read(path)) || {}, path)
    end

    def initialize(data, path)
      @path = path
      @tools = Array(data['toolchain']).map do |t|
        Tool.new(t.fetch('name'), t['pinned']&.to_s, t.fetch('version_command'), t['install'], t['unpinned'],
                 t['developer_dir'])
      end
      @runs_on = data['runs_on']
      @steps = Array(data['steps']).map do |s|
        Step.new(s.fetch('name'), s.fetch('run'), Float(s.fetch('timeout_minutes')), Array(s['tools']))
      end
      @not_mirrored = Array(data['not_mirrored']).map { |d| { 'step' => d.fetch('step'), 'reason' => d['reason'].to_s } }
      @pr_gate = data['pr_gate']
      @pool_labels = Array(data.dig('pool', 'labels')).map(&:to_s)
      @pool_jobs = Array(data.dig('pool', 'jobs')).map(&:to_s)
      validate
    end

    def select(only)
      return steps if only.nil?
      raise Error, "--only gives no step name (known: #{steps.map(&:name).join(', ')})" if only.empty?

      unknown = only - steps.map(&:name)
      raise Error, "unknown step(s): #{unknown.join(', ')} (known: #{steps.map(&:name).join(', ')})" unless unknown.empty?

      steps.select { |s| only.include?(s.name) }
    end

    def tool(name)
      tools.find { |t| t.name == name }
    end

    # What a PR job's `runs-on` must be, or nil when the list sets no image.
    def runs_on_for(job_id)
      return CI.routed_runs_on(pool_labels, runs_on) if pool_jobs.include?(job_id)

      runs_on
    end

    private

    def validate
      dupes = steps.map(&:name).group_by(&:itself).select { |_, v| v.size > 1 }.keys
      raise Error, "#{path}: duplicate step name(s): #{dupes.join(', ')}" unless dupes.empty?

      steps.each do |s|
        raise Error, "#{path}: step name #{s.name.inspect} must be lowercase letters, digits and hyphens" unless s.name =~ /\A[a-z0-9-]+\z/

        missing = s.tools.reject { |t| tool(t) }
        raise Error, "#{path}: step #{s.name} needs undeclared tool(s): #{missing.join(', ')}" unless missing.empty?
      end
      not_mirrored.each do |d|
        raise Error, "#{path}: not_mirrored #{d['step']} has no reason" if d['reason'].strip.empty?
      end
      return if pool_jobs.empty?

      raise Error, "#{path}: pool.jobs needs pool.labels and runs_on" if pool_labels.empty? || runs_on.nil?
      raise Error, "#{path}: SignedAppBuild must never run on the pool" if pool_jobs.include?('SignedAppBuild')
    end
  end

  # Compares the PR workflows with the list. Returns problems, each naming the workflow step or list entry.
  module Parity
    RUNNER_CALL = %r{\A\s*scripts/ci/run(?:\s+--only[ =]([a-z0-9,-]+))?\s*\z}.freeze

    def self.check(root, list)
      problems = []
      covered = Set.new
      pr_jobs = []
      run_steps = []
      Dir.glob(File.join(root, WORKFLOWS_GLOB)).sort.each do |file|
        workflow = YAML.safe_load(File.read(file)) || {}
        next unless pull_request_trigger?(workflow)

        base = File.basename(file)
        (workflow['jobs'] || {}).each do |job_id, job|
          pr_jobs << job_id
          if list.pr_gate && squash(job['if']) != squash(list.pr_gate)
            problems << "#{base} › #{job_id}: its `if:` is not the ci:local label-event gate (pr_gate in #{LIST_PATH})"
          end
          expected = list.runs_on_for(job_id)
          if expected && !(job['runs-on'].is_a?(String) && squash(job['runs-on']) == squash(expected))
            problems << if list.pool_jobs.include?(job_id)
                          "#{base} › #{job_id}: runs-on is not the ci:local pool routing (pool in #{LIST_PATH}): " \
                            "want #{expected}"
                        else
                          "#{base} › #{job_id}: runs-on is #{job['runs-on'].inspect}, the image carrying the pinned " \
                            "toolchain is #{list.runs_on.inspect} (runs_on in #{LIST_PATH})"
                        end
          end
          calls_runner = false
          Array(job['steps']).each_with_index do |step, index|
            next unless step['run']

            key = "#{base} › #{job_id} › #{step['name'] || "step #{index + 1}"}"
            match = RUNNER_CALL.match(step['run'])
            if match.nil?
              run_steps << key
              next
            end
            calls_runner = true
            names = match[1] ? match[1].split(',') : list.steps.map(&:name)
            unknown = names - list.steps.map(&:name)
            problems << "#{key}: runs unknown list step(s) #{unknown.join(', ')}" unless unknown.empty?
            problems << "#{key}: #{SOFT_FAIL}" if soft_fail?(step)
            problems << "#{key}: its own `if:` can skip the runner call" if step.key?('if')
            covered.merge(names)
          end
          problems << "#{base} › #{job_id}: #{SOFT_FAIL}" if calls_runner && soft_fail?(job)
        end
      end

      declared = list.not_mirrored.map { |d| d['step'] }
      (run_steps - declared).each do |key|
        problems << "#{key}: workflow step is neither a `scripts/ci/run` call nor declared in not_mirrored"
      end
      (declared - run_steps).each do |key|
        problems << "not_mirrored names #{key}, which is not a run: step of any pull_request workflow"
      end
      (list.pool_jobs - pr_jobs).each do |job_id|
        problems << "pool job #{job_id} is no job of any pull_request workflow"
      end
      (list.steps.map(&:name) - covered.to_a).each do |name|
        problems << "list step #{name} runs in no pull_request workflow"
      end
      problems
    end

    SOFT_FAIL = '`continue-on-error` lets a failing runner call pass'

    # An expression may evaluate to true, so anything but a literal false counts.
    def self.soft_fail?(node)
      node.key?('continue-on-error') && node['continue-on-error'] != false
    end

    # pull_request_target runs with the base repository's secrets, so it needs the same gates.
    PR_TRIGGERS = %w[pull_request pull_request_target].freeze

    # YAML 1.1 reads the bare key `on` as true.
    def self.pull_request_trigger?(workflow)
      triggers = workflow.key?('on') ? workflow['on'] : workflow[true]
      case triggers
      when Hash then PR_TRIGGERS.any? { |t| triggers.key?(t) }
      else (Array(triggers) & PR_TRIGGERS).any?
      end
    end

    def self.squash(text)
      text.to_s.gsub(/\s+/, ' ').strip
    end
  end

  def self.format_duration(seconds)
    seconds = seconds.round
    return "#{seconds}s" if seconds < 60

    "#{seconds / 60}m#{format('%02d', seconds % 60)}s"
  end

  ERROR_LINE = /error:|\bfailed\b|✘/.freeze
  ERROR_LINES = 20

  # A step can fail early and keep going (test-packages.sh tests every package), so the last lines alone may show
  # only passing output: lead with the log's error lines, then its tail.
  def self.failure_excerpt(text)
    lines = text.gsub(/\e\[[0-9;]*[A-Za-z]/, '').lines.map { |l| l.chomp[0, 300] }
    errors = lines.grep(ERROR_LINE).grep_v(/\A\s*warning:/).uniq.first(ERROR_LINES)
    tail = lines.last(TAIL_LINES)
    return tail.join("\n") if errors.empty? || (errors - tail).empty?

    (["#{errors.size} error line(s):", *errors, '', "Last #{tail.size} lines:", *tail]).join("\n")
  end

  def self.monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def self.capture(env, command, chdir:)
    out = IO.popen(env, BASH + [command], chdir: chdir, err: %i[child out], &:read)
    [out.to_s.strip, $?.success?]
  rescue SystemCallError => e
    [e.message, false]
  end

  class Runner
    def initialize(list, root:, only: nil, results: nil, out: $stdout, github: ENV['GITHUB_ACTIONS'] == 'true')
      @list = list
      @root = root
      @steps = list.select(only)
      @results_path = results
      @out = out
      @github = github
    end

    # Returns the process exit status: 0 all passed, 1 a step failed, 3 the toolchain check failed.
    # toolchain_only stops after that check (`scripts/ci/run --toolchain`).
    def run(toolchain_only: false)
      work = ENV['RUNNER_TEMP'] ? Dir.mktmpdir('ci-work-', ENV['RUNNER_TEMP']) : Dir.mktmpdir('tartelet-ci-')
      env = { 'CI_WORK' => work, 'PATH' => provision.map { |dir| "#{dir}:" }.join + ENV.fetch('PATH') }
      developer_dir = needed_tools.map(&:developer_dir).compact.find { |dir| File.directory?(dir) }
      env['DEVELOPER_DIR'] = developer_dir if developer_dir
      toolchain, mismatches = check_toolchain(env)
      print_toolchain(toolchain, developer_dir)
      unless mismatches.empty?
        mismatches.each { |m| @out.puts(@github ? "::error::toolchain mismatch: #{m}" : "toolchain mismatch: #{m}") }
        write_results(toolchain: toolchain, mismatches: mismatches, steps: [])
        return 3
      end
      if toolchain_only
        write_results(toolchain: toolchain, mismatches: [], steps: [])
        return 0
      end

      started = CI.monotonic
      results = @steps.each_with_index.map { |step, i| run_step(step, i, env, work) }
      total = CI.monotonic - started
      print_summary(results, total)
      write_results(toolchain: toolchain, mismatches: [], steps: results, total_seconds: total.round(1))
      results.all? { |r| r['status'] == 'pass' } ? 0 : 1
    ensure
      FileUtils.rm_rf(work) if work
    end

    private

    def needed_tools
      @steps.flat_map(&:tools).uniq.map { |name| @list.tool(name) }
    end

    def tools_dir
      return File.join(ENV['RUNNER_TEMP'], 'ci-tools') if ENV['RUNNER_TEMP']

      ENV['CI_TOOLS_DIR'] || File.join(Dir.home, 'Library', 'Caches', 'tartelet-ci')
    end

    # Installs every needed tool that has an `install` source; returns the directories to put first on PATH.
    def provision
      needed_tools.select(&:install).map do |tool|
        dest = File.join(tools_dir, "#{tool.name}-#{tool.pinned}")
        stamp = File.join(dest, '.sha256')
        sha = tool.install.fetch('sha256')
        next dest if File.file?(stamp) && File.read(stamp).strip == sha

        FileUtils.rm_rf(dest)
        FileUtils.mkdir_p(dest)
        archive = File.join(dest, File.basename(tool.install.fetch('url')))
        @out.puts "Installing #{tool.name} #{tool.pinned}"
        system('curl', '-fsSL', tool.install.fetch('url'), '-o', archive) || raise(Error, "#{tool.name}: download failed")
        actual = Digest::SHA256.file(archive).hexdigest
        raise Error, "#{tool.name}: checksum #{actual} is not the pinned #{sha}" unless actual == sha

        system('unzip', '-q', '-o', archive, '-d', dest) || raise(Error, "#{tool.name}: unzip failed")
        File.delete(archive)
        File.write(stamp, sha)
        dest
      end
    end

    def check_toolchain(env)
      needed = needed_tools.map(&:name)
      mismatches = []
      report = @list.tools.map do |tool|
        version, ok = CI.capture(env, tool.version_command, chdir: @root)
        # Only the first line; a `| head -1` in the command would fail it under pipefail (SIGPIPE).
        version = version.lines.first.to_s.strip
        entry = { 'name' => tool.name, 'version' => ok ? version : nil, 'pinned' => tool.pinned, 'unpinned' => tool.unpinned }
        if needed.include?(tool.name)
          if !ok
            mismatches << "#{tool.name}: not available (`#{tool.version_command}` failed: #{version})"
          elsif tool.pinned && version != tool.pinned
            mismatches << "#{tool.name}: found #{version}, the workflows pin #{tool.pinned}"
          end
        end
        entry
      end
      [report, mismatches]
    end

    def print_toolchain(report, developer_dir)
      @out.puts 'Toolchain:'
      report.each do |t|
        pin = t['pinned'] ? "pinned #{t['pinned']}" : 'not pinned'
        @out.puts "  #{t['name'].ljust(10)} #{(t['version'] || 'not found').ljust(44)} #{pin}"
      end
      @out.puts "  DEVELOPER_DIR #{developer_dir}" if developer_dir
    end

    def run_step(step, index, env, work)
      log_path = File.join(work, "#{step.name}.log")
      limit = step.timeout_minutes * 60
      header = "[#{index + 1}/#{@steps.size}] #{step.name} (limit #{CI.format_duration(limit)})"
      @out.puts(@github ? "::group::#{header}" : "==> #{header}")
      @out.flush
      started = CI.monotonic
      status, timed_out = execute(step, env, log_path, limit)
      seconds = CI.monotonic - started
      result = timed_out ? 'timeout' : (status.success? ? 'pass' : 'fail')
      @out.puts '::endgroup::' if @github
      @out.puts "<== #{step.name}: #{result.upcase} in #{CI.format_duration(seconds)}"
      @out.puts "::error::#{step.name} #{result == 'timeout' ? 'timed out' : 'failed'}" if @github && result != 'pass'
      {
        'name' => step.name, 'status' => result, 'seconds' => seconds.round(1),
        'timeout_minutes' => step.timeout_minutes, 'exit' => status&.exitstatus,
        'tail' => result == 'pass' ? nil : tail(log_path)
      }
    end

    # Runs the step in its own process group so a timeout or Ctrl-C can stop everything it started.
    def execute(step, env, log_path, limit)
      reader, writer = IO.pipe
      pid = Process.spawn(env, *BASH, step.run, chdir: @root, out: writer, err: writer, in: File::NULL, pgroup: true)
      writer.close
      pump = Thread.new do
        File.open(log_path, 'wb') do |log|
          loop do
            chunk = reader.readpartial(65_536)
            @out.write(chunk)
            @out.flush
            log.write(chunk)
          end
        rescue EOFError, IOError
          nil
        end
      end
      previous = trap('INT') { signal_group(pid, 'INT') && exit(130) }
      waiter = Process.detach(pid)
      timed_out = waiter.join(limit).nil?
      if timed_out
        signal_group(pid, 'TERM')
        signal_group(pid, 'KILL') unless waiter.join(10)
        waiter.join
      end
      # Anything the step left running in its group would hold the pipe open.
      signal_group(pid, 'TERM')
      pump.join(5) || reader.close
      [waiter.value, timed_out]
    ensure
      trap('INT', previous || 'DEFAULT')
    end

    def signal_group(pid, signal)
      Process.kill(signal, -pid)
      true
    rescue Errno::ESRCH, Errno::EPERM
      true
    end

    def tail(log_path)
      return '' unless File.file?(log_path)

      CI.failure_excerpt(File.binread(log_path).force_encoding('UTF-8').scrub)
    end

    def print_summary(results, total)
      @out.puts
      @out.puts "Summary (#{CI.format_duration(total)}):"
      results.each do |r|
        @out.puts "  #{r['status'].upcase.ljust(7)} #{r['name'].ljust(18)} #{CI.format_duration(r['seconds'])}"
      end
      return unless @github && ENV['GITHUB_STEP_SUMMARY']

      rows = results.map { |r| "| #{r['name']} | #{r['status']} | #{CI.format_duration(r['seconds'])} |" }
      File.open(ENV['GITHUB_STEP_SUMMARY'], 'a') { |f| f.puts(['| Step | Result | Time |', '|---|---|---|', *rows].join("\n")) }
    end

    def write_results(data)
      return unless @results_path

      File.write(@results_path, JSON.pretty_generate(data))
    end
  end
  # The PR comment and commit statuses scripts/ci/pr posts for a full local run.
  module Signoff
    MARKER = '<!-- tartelet-ci-local-signoff -->'
    ICON = { 'pass' => '✅', 'fail' => '❌', 'timeout' => '⏱️' }.freeze
    VERB = { 'pass' => 'passed', 'fail' => 'FAILED', 'timeout' => 'TIMED OUT' }.freeze

    # Why this run must not be signed off, or nil. The runner stops before any step when a tool differs from its
    # pin; a signoff re-reads that verdict so a green status can never rest on another compiler.
    def self.refusal(results)
      return nil if results.key?('toolchain') && Array(results['mismatches']).empty?

      reasons = Array(results['mismatches'])
      reasons = ['the run reported no toolchain'] if reasons.empty?
      "refusing to sign off: the toolchain here is not the pinned one:\n#{reasons.map { |r| "  #{r}" }.join("\n")}"
    end

    def self.status(step, base:)
      description = "#{VERB.fetch(step['status'])} in #{CI.format_duration(step['seconds'])} locally, " \
                    "merged onto base #{base[0, 7]}"
      { 'state' => step['status'] == 'pass' ? 'success' : 'failure', 'context' => "signoff/#{step['name']}",
        'description' => description[0, 140] }
    end

    def self.comment(pr:, head:, base:, results:, list:, started:, macos:)
      steps = results['steps']
      failed = steps.reject { |s| s['status'] == 'pass' }
      headline = failed.empty? ? '✅ all steps passed' : "❌ failed: #{failed.map { |s| s['name'] }.join(', ')}"
      lines = [
        MARKER,
        "## Local CI signoff: #{headline}",
        '',
        "Ran on a local Mac (macOS #{macos}), started #{started.strftime('%Y-%m-%d %H:%M UTC')}, " \
        "#{CI.format_duration(results['total_seconds'])} in all, by `scripts/ci/pr`.",
        "Tested head `#{head[0, 7]}` merged onto base `#{pr['baseRefName']}` @ `#{base[0, 7]}`, " \
        "the same merge GitHub's `pull_request` checkout tests. Statuses: `signoff/<step>` on `#{head[0, 7]}`.",
        '',
        '| Step | Result | Time | Limit |',
        '|---|---|---|---|'
      ]
      steps.each do |s|
        lines << "| `#{s['name']}` | #{ICON.fetch(s['status'])} #{s['status']} | #{CI.format_duration(s['seconds'])} | " \
                 "#{CI.format_duration(s['timeout_minutes'] * 60)} |"
      end
      failed.each do |s|
        lines += ['', "<details><summary>#{ICON.fetch(s['status'])} #{s['name']}: error lines and last #{TAIL_LINES} lines</summary>", '',
                  '````text', s['tail'].to_s, '````', '</details>']
      end
      lines += ['', '**Not run locally**']
      lines += list.not_mirrored.map { |d| "- `#{d['step']}`: #{d['reason']}" }
      lines += ['', '**Toolchain** (pinned versions were checked before any step ran)', '',
                '| Tool | Here | Workflows |', '|---|---|---|']
      results['toolchain'].each do |t|
        remote = t['pinned'] ? "pinned #{t['pinned']}" : "not pinned: #{t['unpinned']}"
        lines << "| #{t['name']} | #{t['version'] || 'not found'} | #{remote} |"
      end
      lines += ['', '---',
                '<sub>Honour-based: these results come from the poster’s own Mac, and GitHub Free enforces no required ' \
                'check, so this signoff neither blocks nor permits a merge by itself. Rerunning `scripts/ci/pr` updates ' \
                "this comment. The `#{LABEL}` label is separate: it moves the lint and test jobs to the self-hosted " \
                'pool, and the signoff neither needs nor sets it.</sub>']
      lines.join("\n")
    end
  end
end
