require 'faye/websocket'
require 'eventmachine'
require 'io/console'

# Runs the websocket side of an SSM session: prints what the container sends
# and forwards what the user types.
class WebSocketHandler
  # Seconds between checks for typed input and window size changes.
  POLL_INTERVAL = 0.02
  # Most bytes sent in one input message.
  INPUT_CHUNK = 1024

  # @param stream_url [String] websocket URL returned by ECS ExecuteCommand
  # @param token_msg [String] JSON message that opens the data channel
  # @param interactive [Boolean] whether to forward keyboard input
  # @param log [Logger] debug log
  # @param ssm [SSM] session that numbers and builds outgoing messages
  # @param input [IO] where keystrokes are read from
  # @param output [IO] where the container's output is written
  def initialize(stream_url, token_msg, interactive, log, ssm, input: $stdin, output: $stdout)
    @stream_url = stream_url
    @token_msg = token_msg
    @interactive = interactive
    @log = log
    @ssm = ssm
    @input = input
    @output = output
    @ready = false
    @last_size = nil
  end

  # Encodes an agent message and sends it as a binary frame.
  #
  # @param msg [Hash] message from {MessageBuilder}
  # @return [void]
  def send_msg(msg)
    @ws.send(MessageBuilder.agent_message_to_buffer(msg))
  end

  # Connects and blocks until the session ends.
  #
  # @return [void]
  def open_socket
    closed = nil
    with_raw_terminal do
      EM.run do
        # websocket-driver >= 0.8 hands binary frames over as a String by default.
        # MessageBuilder works on byte arrays, so ask for the old array format.
        @ws = Faye::WebSocket::Client.new(@stream_url, nil, binary_data_format: :array)

        @ws.on(:open) { @ws.send(@token_msg) }
        @ws.on(:message) { |event| handle_message(MessageBuilder.decode_message(event.data)) }
        @ws.on(:error) { |event| @log.error("Websocket error: #{event.message}") }
        @ws.on(:close) do |event|
          closed = event
          EM.stop
        end

        EM.add_periodic_timer(POLL_INTERVAL) { poll_terminal } if @interactive
      end
    end
    @output.puts "Connection closed: #{closed.code}, #{closed.reason}" if closed
  end

  # Handles one decoded message from the agent.
  #
  # @param msg [Hash] message from {MessageBuilder.decode_message}
  # @return [void]
  def handle_message(msg)
    if msg[:message_type] == 'output_stream_data' && msg[:payload_type] == 1
      # Flush every time: prompts and cursor queries don't end in a newline.
      @output.write(msg[:payload])
      @output.flush
      send_msg(MessageBuilder.build_acknowledge(msg[:message_type], msg[:sequence_number], msg[:message_id]))
      # The agent is listening once it has sent output, so the size is safe to send now.
      @ready = true
    elsif msg[:message_type] == 'channel_closed'
      # In raw mode Ctrl-C goes to the container, so don't wait for the server to hang up.
      @log.debug('Channel closed by the agent')
      @ws.close
    elsif msg[:message_type] == 'acknowledge'
      @log.debug("Received ack message: #{msg}")
    else
      @log.debug("Received unknown message: #{msg}")
    end
  end

  # Sends the window size if it changed, then any waiting keystrokes.
  #
  # @return [void]
  def poll_terminal
    return unless @ws.ready_state == Faye::WebSocket::API::OPEN

    send_size if @ready
    typed = @input.read_nonblock(INPUT_CHUNK, exception: false)
    @ssm.build_input_message(typed) if typed.is_a?(String)
  rescue EOFError, Errno::EIO
    nil
  end

  # Runs the block with the terminal in raw mode, so every key and every reply
  # from the terminal reaches the container at once. Always restores the terminal.
  #
  # @yield with the terminal in raw mode, or unchanged if input isn't a terminal
  # @return [Object] the block's result
  def with_raw_terminal
    return yield unless @interactive && @input.tty?

    saved = @input.console_mode
    begin
      @input.raw!
      yield
    ensure
      @input.console_mode = saved
    end
  end

  # Sends a message that is already encoded.
  #
  # @param message [String, Array<Integer>] frame to send
  # @return [void]
  def send_message(message)
    @ws.send(message)
  end

  private

  # Tells the container how big the window is, when that has changed.
  #
  # @return [void]
  def send_size
    return unless @input.tty?

    rows, cols = @input.winsize
    return if [rows, cols] == @last_size || rows.zero? || cols.zero?

    @last_size = [rows, cols]
    @ssm.send_size(rows: rows, cols: cols)
  end
end
