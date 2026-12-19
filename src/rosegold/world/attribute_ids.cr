module Rosegold::AttributeIds
  record Ids,
    movement_speed : UInt32,
    mining_efficiency : UInt32,
    block_break_speed : UInt32,
    submerged_mining_speed : UInt32,
    block_interaction_range : UInt32,
    entity_interaction_range : UInt32,
    scale : UInt32

  # minecraft:attribute registry indices; 26.2 inserts attributes that shift these ids.
  LEGACY = Ids.new(
    movement_speed: 22_u32,
    mining_efficiency: 20_u32,
    block_break_speed: 5_u32,
    submerged_mining_speed: 29_u32,
    block_interaction_range: 6_u32,
    entity_interaction_range: 10_u32,
    scale: 25_u32,
  )

  CURRENT = Ids.new(
    movement_speed: 26_u32,
    mining_efficiency: 24_u32,
    block_break_speed: 7_u32,
    submerged_mining_speed: 34_u32,
    block_interaction_range: 8_u32,
    entity_interaction_range: 13_u32,
    scale: 30_u32,
  )

  BY_PROTOCOL = {
    772_u32 => LEGACY,
    773_u32 => LEGACY,
    774_u32 => LEGACY,
    775_u32 => LEGACY,
    776_u32 => CURRENT,
    777_u32 => CURRENT,
    778_u32 => CURRENT,
    779_u32 => CURRENT,
  }

  def self.for(protocol : UInt32) : Ids?
    BY_PROTOCOL[protocol]?
  end
end
