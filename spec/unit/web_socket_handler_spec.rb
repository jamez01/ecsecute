require 'json'
require 'logger'
require 'pty'
require 'stringio'
require 'timeout'
require 'ecsecute/ssm'

RSpec.describe WebSocketHandler do
  let(:socket) { instance_double(Faye::WebSocket::Client, ready_state: Faye::WebSocket::API::OPEN, close: nil) }
  let(:frames) { [] }
  let(:output) { StringIO.new }
  let(:ssm) { SSM.allocate }
  let(:pty) { PTY.open }
  let(:keyboard) { pty[0] }
  let(:terminal) { pty[1] }
  let(:handler) do
    described_class.new('wss://example', 'token', true, Logger.new(nil), ssm, input: terminal, output: output)
  end

  before do
    terminal.winsize = [40, 120]
    allow(socket).to receive(:send) { |frame| frames << MessageBuilder.decode_message(frame) }
    handler.instance_variable_set(:@ws, socket)
    ssm.instance_variable_set(:@log, Logger.new(nil))
    ssm.instance_variable_set(:@message_sequence_number, 0)
    ssm.instance_variable_set(:@web_socket_handler, handler)
  end

  after { pty.each(&:close) }

  def output_message(text)
    { message_type: 'output_stream_data', payload_type: 1, payload: text, sequence_number: 0,
      message_id: '00112233-4455-6677-8899-aabbccddeeff' }
  end

  def sent(type)
    frames.select { |f| f[:message_type] == 'input_stream_data' && f[:payload_type] == type }
  end

  def poll_until
    Timeout.timeout(2) { (handler.poll_terminal; sleep 0.01) until yield }
  end

  it 'passes a cursor position reply on without waiting for Enter' do
    handler.with_raw_terminal do
      keyboard.write("\e[12;5R")
      poll_until { sent(1).any? }
    end
    expect(sent(1).map { |f| f[:payload] }.join).to eq("\e[12;5R")
  end

  it 'passes Ctrl-C and Enter through unchanged' do
    handler.with_raw_terminal do
      keyboard.write("\x03\r")
      poll_until { sent(1).sum { |f| f[:payload].length } == 2 }
    end
    expect(sent(1).map { |f| f[:payload] }.join).to eq("\x03\r")
  end

  it 'restores the terminal, even after an error' do
    before = `stty -g -F #{terminal.path}`
    during = nil
    expect do
      handler.with_raw_terminal { during = `stty -g -F #{terminal.path}`; raise 'boom' }
    end.to raise_error('boom')
    expect(during).not_to eq(before)
    expect(`stty -g -F #{terminal.path}`).to eq(before)
  end

  it 'sends the window size after the first output, then only when it changes' do
    handler.poll_terminal
    expect(sent(3)).to be_empty

    handler.handle_message(output_message('$ '))
    2.times { handler.poll_terminal }
    terminal.winsize = [50, 200]
    2.times { handler.poll_terminal }

    expect(sent(3).map { |f| JSON.parse(f[:payload]) })
      .to eq([{ 'cols' => 120, 'rows' => 40 }, { 'cols' => 200, 'rows' => 50 }])
    expect(sent(3).map { |f| f[:sequence_number] }).to eq([0, 1])
  end

  it 'prints and acknowledges output' do
    handler.handle_message(output_message("irb> \e[6n"))
    expect(output.string).to eq("irb> \e[6n")
    expect(frames.last[:message_type]).to eq('acknowledge')
  end

  it 'closes the socket when the agent closes the channel' do
    handler.handle_message(message_type: 'channel_closed')
    expect(socket).to have_received(:close)
  end
end
