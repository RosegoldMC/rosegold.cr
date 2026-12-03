class Rosegold::Clientbound::SetPassengers < Rosegold::Clientbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x64_u32, # MC 1.21.8
           774_u32 => 0x69_u32, # MC 1.21.11
           773_u32 => 0x69_u32, # MC 1.21.9
           775_u32 => 0x6B_u32, # MC 26.1
           776_u32 => 0x6B_u32, # MC 26.2
           777_u32 => 0x6D_u32,
    1073742175_u32 => 0x6E_u32,
  })

  property \
    entity_id : UInt32,
    passengers : Array(UInt32)

  def initialize(@entity_id, @passengers)
  end

  def self.read(packet)
    entity_id = packet.read_var_int
    passenger_count = packet.read_var_int
    passengers = passenger_count.times.map { packet.read_var_int }.to_a

    self.new(entity_id, passengers)
  end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      buffer.write entity_id
      buffer.write(passengers.size)
      passengers.each do |eid|
        buffer.write eid
      end
    end.to_slice
  end

  def callback(client)
    Log.debug { "Received set passengers packet for entity ID #{entity_id}, passengers: #{passengers}" }
    if entity = client.dimension.entities[entity_id]?
      entity.passenger_ids = passengers
      entity.update_passengers client
    else
      Log.warn { "Received set passengers packet for unknown entity ID #{entity_id}" }
    end
  end
end
