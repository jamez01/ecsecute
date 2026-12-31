require 'faye/websocket'
require 'logger'
require 'securerandom'
require 'digest'
require_relative 'web_socket_handler'
require_relative 'message_builder'
require_relative 'utils'

class SSM
  def initialize(region: 'us-east-1', interactive: true, token:, stream_url:)
    @log = Logger.new("./ssm.log")
    # The agent expects client input to start at sequence 0. Anything higher is
    # acked but buffered until 0 arrives, so starting at 1 hangs the session.
    @message_sequence_number = 0
    @region = region
    @interactive = true
    @token = token
    @stream_url = stream_url
    @token_msg = MessageBuilder.build_token_message(token)
    @web_socket_handler = WebSocketHandler.new(@stream_url, @token_msg, @interactive, @log, self)
    @web_socket_handler.open_socket
  end

  def sequence
    @message_sequence_number += 1
    @message_sequence_number - 1
  end

  def handle_message(connection,msg)
  end

  # Sends the terminal's window size to the container.
  #
  # @param rows [Integer] window height in lines
  # @param cols [Integer] window width in characters
  # @return [void]
  def send_size(rows:, cols:)
    message = MessageBuilder.build_size_message({ rows: rows, cols: cols }, sequence)
    @log.debug("Sending size message: #{message}")
    @web_socket_handler.send_msg(message)
  end

  def build_acknowledge(message_type, sequence_number, message_id)
    ack_message = MessageBuilder.build_acknowledge(message_type, sequence_number, message_id)
    @log.debug("Sending ack message: #{ack_message}")
    @web_socket_handler.send_message(ack_message)
  end

  def build_input_message(text)
    input_message = MessageBuilder.build_input_message(text, sequence)
    # Every keystroke passes through here, passwords included, so log only the length.
    @log.debug("Sending input message: sequence #{input_message[:sequence_number]}, #{text.bytesize} bytes")
    @web_socket_handler.send_msg(input_message)
  end
end