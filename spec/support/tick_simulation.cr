require "./protocol_selection"

class SpecSupport::TickSimulation < Rosegold::Client
  MAX_STEPS = 1_000

  getter sent_packets = [] of Rosegold::Serverbound::Packet

  def initialize(feet : Rosegold::Vec3d = Rosegold::Vec3d.new(8.5, 1.0, 8.5))
    super("localhost")
    self.current_protocol_state = Rosegold::ProtocolState::PLAY
    load_empty_chunk(0, 0)
    player.feet = feet
    player.on_ground = true
    player.health = 20_f32
    player.food = 20_u32
    physics.paused = false
  end

  def connected?
    true
  end

  def queue_packet(packet : Rosegold::Serverbound::Packet)
    send_packet!(packet)
  end

  def send_packet!(packet : Rosegold::Serverbound::Packet)
    sent_packets << packet
  end

  def input
    interactions
  end

  def movement
    physics
  end

  def world
    dimension
  end

  def load_empty_chunk(x : Int32, z : Int32)
    data = Minecraft::IO::Memory.new
    (dimension.world_height >> 4).times { Rosegold::Section.empty.write(data) }
    dimension.load_chunk(Rosegold::Chunk.new(x, z, Minecraft::IO::Memory.new(data.to_slice), dimension))
  end

  def state(name : String) : UInt16
    Rosegold::MCData.default.blocks.find! { |block| block.id_str == name }.min_state_id
  end

  def set_block(location : Rosegold::Vec3i, name : String) : UInt16
    unless dimension.block_state(location)
      raise ArgumentError.new("Load the chunk and choose an in-bounds cell before setting #{location}")
    end
    block_state = state(name)
    dimension.set_block_state(location, block_state)
    unless dimension.block_state(location) == block_state
      raise ArgumentError.new("Could not set #{name} at #{location}")
    end
    block_state
  end

  def step(ticks : Int32 = 1) : Nil
    unless 0 <= ticks <= MAX_STEPS
      raise ArgumentError.new("Tick count must be between 0 and #{MAX_STEPS}")
    end
    ticks.times { tick_frame }
  end
end
