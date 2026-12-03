require 'json'
require 'digest'
require 'ecsecute/message_builder'

RSpec.describe MessageBuilder do
  let(:message_id) { '00112233-4455-6677-8899-aabbccddeeff' }
  let(:payload) { "ls\n" }
  let(:message) { MessageBuilder.build_input_message(payload, 0).merge(message_id: message_id) }
  let(:buffer) { MessageBuilder.agent_message_to_buffer(message) }

  describe '.agent_message_to_buffer' do
    it 'writes the message id as 16 bytes with the 8-byte halves swapped' do
      expected = [0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
                  0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77]
      expect(buffer[64, 16]).to eq(expected)
    end

    it 'leaves the payload digest intact after the message id' do
      expect(buffer[80, 32]).to eq(Digest::SHA256.digest(payload).bytes)
    end

    it 'keeps leading zero bytes in the message id' do
      id = '00000000-0000-0001-0000-000000000002'
      buf = MessageBuilder.agent_message_to_buffer(message.merge(message_id: id))
      expect(buf[64, 16]).to eq([0] * 7 + [2] + [0] * 7 + [1])
    end

    it 'produces a buffer the decoder reads back' do
      decoded = MessageBuilder.decode_message(buffer)
      expect(decoded).to include(message_id: message_id, payload: payload, sequence_number: 0)
    end
  end
end
