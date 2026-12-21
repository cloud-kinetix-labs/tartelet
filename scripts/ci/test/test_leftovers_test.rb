# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

class TestLeftoversTest < Minitest::Test
  def test_killed_worker_is_reported_and_only_its_workspace_is_removed
    Dir.mktmpdir do |dir|
      swift = File.join(dir, 'swift')
      File.write(swift, <<~'SH')
        #!/bin/sh
        set -eu
        root="/tmp/tartelet-tests-$TARTELET_TEST_RUN-$$"
        echo "$root"
        mkdir -m 700 "$root" "$root/locked" "$root-unrelated"
        touch "$root/locked/file" "$root-unrelated/keep"
        ln -s "$root-unrelated" "$root/link"
        chmod 500 "$root/locked"
        kill -KILL $$
      SH
      File.chmod(0o700, swift)
      checker = File.expand_path('../../check-test-leftovers.rb', __dir__)
      out, err, status = Open3.capture3({ 'PATH' => "#{dir}:#{ENV.fetch('PATH')}" }, RbConfig.ruby, checker, 'Packages/Control')
      root = out.lines.first.to_s.strip
      assert_match %r{\A/tmp/tartelet-tests-[0-9A-F-]{36}-\d+\z}, root
      begin
        refute status.success?
        assert_includes err, "FAILED: test leftover: #{root}\n"
        assert File.file?("#{root}-unrelated/keep")
        refute File.exist?(root), "killed worker left #{root}"
      ensure
        [root, "#{root}-unrelated"].each { |path| FileUtils.remove_entry_secure(path) if File.exist?(path) }
      end
    end
  end
end
