# frozen_string_literal: true

# Shared vendored library across herdr-{artifact,gh,proc,slack}-inbox.
# Bump VERSION and sync to sibling repos when changing.
module AgentInbox
  VERSION = "0.1.0".freeze

  module Terminal
    class Session
      def initialize(input: $stdin, output: $stdout)
        @input, @output = input, output
      end

      def run
        raw = @input.tty? && @input.respond_to?(:raw)
        @input.raw { enter; yield } if raw
        enter unless raw
        yield unless raw
      ensure
        leave
      end

      private

      def enter
        @output.write("\e[?1049h\e[?25l")
        @output.flush
        @entered = true
      end

      def leave
        return unless @entered

        @output.write("\e[?25h\e[?1049l")
        @output.flush
        @entered = false
      rescue IOError, SystemCallError
        nil
      end
    end

    class Screen
      def initialize(output: $stdout)
        @output = output
      end

      def size(io = @output)
        io.winsize
      rescue IOError, SystemCallError, NoMethodError
        [24, 80]
      end

      def clear
        @output.write("\e[H\e[2J")
      end

      def frame(lines, rows: nil, separator: "\r\n")
        clear
        @output.write(lines.first(rows || lines.length).join(separator))
        @output.flush
      end
    end

    class InputLoop
      def initialize(input:, interval: nil, poll_io: nil, job: nil, clock: nil)
        @input, @interval, @poll_io, @job = input, interval, poll_io, job
        @clock = clock || -> { ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) }
        @deadline = nil
      end

      def wait(readers:, deadline: nil, max_wait: nil, now: nil, job: nil)
        current = now || @clock.call
        @deadline ||= current + @interval if @interval
        waits = []
        deadlines = [deadline, @deadline].compact
        waits << [deadlines.min - current, 0].max unless deadlines.empty?
        waits << max_wait if max_wait
        ready = IO.select(readers, nil, nil, waits.empty? ? nil : waits.min)
        job.call(ready, current) if job
        @deadline = @clock.call + @interval if ready.nil? && @interval
        ready
      end

      def read_key
        @input.getc
      end

      def now
        @clock.call
      end

      def next_key
        loop do
          now = @clock.call
          @deadline ||= now + @interval if @interval
          timeout = @deadline && [@deadline - now, 0].max
          readers = [@input]
          readers << @poll_io if @poll_io
          ready = IO.select(readers, nil, nil, timeout)
          unless ready
            @job.call(now) if @job
            @deadline = @clock.call + @interval if @interval
            next
          end
          @job.call(@clock.call) if @poll_io && ready[0].include?(@poll_io) && @job
          return @input.read(1) if ready[0].include?(@input)
        end
      end

      def next_deadline
        @deadline
      end
    end

    module Keys
      module_function

      def up?(key)
        ["k", "\e[A", "\eOA"].include?(key)
      end

      def down?(key)
        ["j", "\e[B", "\eOB"].include?(key)
      end

      def enter?(key)
        ["\r", "\n"].include?(key)
      end

      def escape?(key)
        key == "\e"
      end

      def vertical(key)
        return 1 if down?(key)
        return -1 if up?(key)
        nil
      end
    end
  end

  module Display
    module Text
      module_function

      def clean(text, collapse: true, control_range: "\x00-\x08\x0b-\x1f\x7f")
        value = text.to_s.gsub(/\e(?:\[[0-?]*[ -\/]*[@-~]|\][^\a]*(?:\a|\e\\))/, "")
        value = value.gsub(/[#{control_range}]/, " ")
        collapse ? value.gsub(/\s+/, " ").strip : value
      end

      def cell_width(char)
        cp = char.ord
        return 0 if (0x300..0x36f).cover?(cp) || (0xfe00..0xfe0f).cover?(cp) || cp == 0x200d
        return 2 if (0x1100..0x115f).cover?(cp) || (0x2329..0x232a).cover?(cp) ||
                    (0x2e80..0xa4cf).cover?(cp) || (0xac00..0xd7a3).cover?(cp) ||
                    (0xf900..0xfaff).cover?(cp) || (0xfe10..0xfe6f).cover?(cp) ||
                    (0xff01..0xff60).cover?(cp) || (0xffe0..0xffe6).cover?(cp) ||
                    (0x1f300..0x1faff).cover?(cp) || (0x20000..0x3fffd).cover?(cp)
        1
      end

      def width(text)
        text.each_char.sum { |char| cell_width(char) }
      end

      def clip(text, limit, collapse: true, control_range: "\x00-\x08\x0b-\x1f\x7f")
        return "" if limit <= 0
        result = +""
        used = 0
        clean(text, collapse: collapse, control_range: control_range).each_char do |char|
          cells = cell_width(char)
          break if used + cells > limit
          result << char
          used += cells
        end
        result + (" " * (limit - used))
      end

      def wrap(text, limit, collapse: true)
        return [] if limit <= 0
        text.to_s.split("\n", -1).flat_map do |raw_paragraph|
          paragraph = clean(raw_paragraph, collapse: collapse)
          rows = [+""]
          paragraph.each_char do |char|
            cells = cell_width(char)
            rows << +"" if width(rows.last) + cells > limit
            rows.last << char
          end
          rows
        end
      end
    end

    class StatusBar
      def self.render(left, right, width, colored_parts: nil, collapse: true)
        plain_left = colored_parts ? colored_parts.map(&:first).join : left
        used = Text.width(plain_left)
        return Text.clip(plain_left, width, collapse: collapse) if used > width
        right_width = Text.width(right)
        gap = width - used - right_width
        prefix = if colored_parts
                   colored_parts.map { |text, color| color.to_s.empty? ? text : "#{color}#{text}\e[0m" }.join
                 else
                   left
                 end
        gap >= 2 ? "#{prefix}#{' ' * gap}#{right}" : "#{prefix}#{' ' * (width - used)}"
      end
    end
  end

  module Hc
    class OscStatusReporter
      def initialize(output: $stdout, osc: true)
        @output, @state, @osc = output, nil, osc
      end

      def report(state)
        return if state == @state
        @state = state
        return unless @osc

        @output.write("\e]7501;state=#{state}\e\\")
        @output.flush
      end
    end
  end

  module Process
    class CommandRunner
      def self.capture(*argv, **options)
        require "open3"
        Open3.capture3(*argv, **options)
      end

      def initialize(argv)
        raise ArgumentError, "argv must be a nonempty array" unless argv.is_a?(Array) && !argv.empty?
        @argv = argv
      end

      def capture(*args, **options)
        require "open3"
        Open3.capture3(*@argv, *args, **options)
      end
    end
  end
end
