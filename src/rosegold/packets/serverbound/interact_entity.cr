require "../packet"

class Rosegold::Serverbound::InteractEntity < Rosegold::Serverbound::Packet
  include Rosegold::Packets::ProtocolMapping
  packet_ids({
           772_u32 => 0x19_u32, # MC 1.21.8
           774_u32 => 0x19_u32, # MC 1.21.11
           773_u32 => 0x19_u32, # MC 1.21.9
           775_u32 => 0x1A_u32, # MC 26.1
           776_u32 => 0x1A_u32, # MC 26.2
           777_u32 => 0x1A_u32,
    1073742175_u32 => 0x1A_u32,
  })

  enum Action
    Interact; Attack; InteractAt
  end

  property \
    entity_id : UInt64,
    action : Action,
    target_x : Float32? = nil,
    target_y : Float32? = nil,
    target_z : Float32? = nil,
    hand : Hand? = nil
  property? \
    sneaking : Bool = false

  def initialize(
    @entity_id : UInt64,
    @action : Action,
    @target_x : Float32? = nil,
    @target_y : Float32? = nil,
    @target_z : Float32? = nil,
    @hand : Hand? = nil,
    @sneaking : Bool = false,
  ); end

  def write : Bytes
    Minecraft::IO::Memory.new.tap do |buffer|
      buffer.write self.class.packet_id_for_protocol(Client.protocol_version)
      if Client.protocol_version >= 773_u32
        buffer.write entity_id.to_u32
      else
        buffer.write entity_id
      end

      if Client.protocol_version >= 775_u32
        # 26.1: flat format — hand + location + usingSecondaryAction (no action enum)
        buffer.write (hand || Hand::MainHand).value
        buffer.write_lp_vec3(
          (target_x || 0.0_f32).to_f64,
          (target_y || 0.0_f32).to_f64,
          (target_z || 0.0_f32).to_f64,
        )
        buffer.write sneaking?
      else
        buffer.write action.value

        if action == Action::InteractAt
          buffer.write target_x.not_nil! # ameba:disable Lint/NotNil
          buffer.write target_y.not_nil! # ameba:disable Lint/NotNil
          buffer.write target_z.not_nil! # ameba:disable Lint/NotNil
        end

        if action == Action::Interact || action == Action::InteractAt
          buffer.write hand.not_nil!.value # ameba:disable Lint/NotNil
        end

        buffer.write sneaking?
      end
    end.to_slice
  end
end
