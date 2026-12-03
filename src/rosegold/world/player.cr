require "./look"
require "./vec3"
require "./attribute_snapshot"

class Rosegold::Player
  # 26.2 adds four attributes before movement_speed, shifting its registry id.
  MOVEMENT_SPEED_ATTRIBUTE_IDS = {
           772_u32 => 22_u32,
           773_u32 => 22_u32,
           774_u32 => 22_u32,
           775_u32 => 22_u32,
           776_u32 => 26_u32,
           777_u32 => 26_u32,
    1073742175_u32 => 26_u32,
  }
  SPRINT_EXCLUDED_MODIFIER_IDS = Set{Rosegold::AttributeSnapshot::SPRINTING_MODIFIER_ID}

  DEFAULT_AABB  = AABBf.new -0.3, 0.0, -0.3, 0.3, 1.8, 0.3
  SNEAKING_AABB = AABBf.new -0.3, 0.0, -0.3, 0.3, 1.5, 0.3
  CRAWLING_AABB = AABBf.new -0.3, 0.0, -0.3, 0.3, 0.625, 0.3

  DEFAULT_EYE_HEIGHT  = 1.62
  SNEAKING_EYE_HEIGHT = 1.27
  CRAWLING_EYE_HEIGHT = 0.40

  @mutex = Mutex.new

  @feet : Vec3d = Vec3d::ORIGIN
  @velocity : Vec3d = Vec3d::ORIGIN
  @look : Look = Look::SOUTH

  property \
    uuid : UUID?,
    username : String?, # Note: The server may give us a different name than we used during authentication.
    entity_id : UInt64 = 0,
    health : Float32 = 0,
    food : UInt32 = 0,
    saturation : Float32 = 0,
    experience_level : UInt32 = 0,
    total_experience : UInt32 = 0,
    experience_progress : Float32 = 0,
    hotbar_selection : UInt32 = 0,
    gamemode : Int8 = 0,
    effects : Array(EntityEffect) = [] of EntityEffect,
    flying_speed : Float32 = 0.05_f32,
    field_of_view_modifier : Float32 = 0.1_f32
  property attributes : Hash(UInt32, AttributeSnapshot) = Hash(UInt32, AttributeSnapshot).new
  property fall_distance : Float64 = 0.0
  property? \
    on_ground : Bool = false,
    sneaking : Bool = false,
    sprinting : Bool = false,
    in_water : Bool = false,
    invulnerable : Bool = false,
    flying : Bool = false,
    allow_flying : Bool = false,
    creative_mode : Bool = false,
    using_item : Bool = false

  # Like a vanilla local game mode change, resets the instabuild ability that
  # a later PlayerAbilities packet may override.
  def gamemode=(value : Int8)
    @gamemode = value
    @creative_mode = value == 1
  end

  def feet
    @mutex.synchronize { @feet }
  end

  def feet=(value : Vec3d)
    @mutex.synchronize { @feet = value }
  end

  def velocity
    @mutex.synchronize { @velocity }
  end

  def velocity=(value : Vec3d)
    @mutex.synchronize { @velocity = value }
  end

  def look
    @mutex.synchronize { @look }
  end

  def look=(value : Look)
    @mutex.synchronize { @look = value }
  end

  def aabb
    # TODO crawling
    return SNEAKING_AABB + feet if sneaking?
    DEFAULT_AABB + feet
  end

  def eyes
    # TODO crawling
    return feet.up SNEAKING_EYE_HEIGHT if sneaking?
    feet.up DEFAULT_EYE_HEIGHT
  end

  def effect_by_name(name)
    effects.find { |effect| effect.effect.name == name.downcase.gsub(' ', '_') }
  end

  def speed_level : Int32
    effects.find { |e| e.effect == EntityEffect::Effect::Speed }.try { |e| e.amplifier.to_i32 + 1 } || 0
  end

  def slowness_level : Int32
    effects.find { |e| e.effect == EntityEffect::Effect::Slowness }.try { |e| e.amplifier.to_i32 + 1 } || 0
  end

  def jump_boost_level : Int32
    effects.find { |e| e.effect == EntityEffect::Effect::JumpBoost }.try { |e| e.amplifier.to_i32 + 1 } || 0
  end

  def has_slow_falling? : Bool
    effects.any? { |e| e.effect == EntityEffect::Effect::SlowFalling }
  end

  def levitation_level : Int32
    effects.find { |e| e.effect == EntityEffect::Effect::Levitation }.try { |e| e.amplifier.to_i32 + 1 } || 0
  end

  def apply_attribute_snapshots(snapshots : Array(AttributeSnapshot)) : Nil
    snapshots.each { |snapshot| attributes[snapshot.attribute_id] = snapshot }
  end

  def clear_attributes : Nil
    attributes.clear
  end

  def movement_speed_attribute : AttributeSnapshot?
    id = MOVEMENT_SPEED_ATTRIBUTE_IDS[Rosegold::Client.protocol_version]?
    id ? attributes[id]? : nil
  end

  def mining_efficiency : Float32?
    player_attribute_value(20_u32, 24_u32, 1024.0).try(&.to_f32)
  end

  def block_break_speed : Float32
    player_attribute_value(5_u32, 7_u32, 1024.0).try(&.to_f32) || 1.0_f32
  end

  def submerged_mining_speed(aqua_affinity : Bool) : Float32
    player_attribute_value(29_u32, 34_u32, 20.0).try(&.to_f32) || (aqua_affinity ? 1.0_f32 : 0.2_f32)
  end

  def block_interaction_range : Float64
    player_attribute_value(6_u32, 8_u32, 64.0) || (gamemode == 1 ? 5.0 : 4.5)
  end

  def entity_interaction_range : Float64
    player_attribute_value(10_u32, 13_u32, 64.0) || (gamemode == 1 ? 5.0 : 3.0)
  end

  private def player_attribute_value(legacy_id : UInt32, current_id : UInt32, max : Float64) : Float64?
    id = case Client.protocol_version
         when 772, 773, 774, 775   then legacy_id
         when 776, 777, 1073742175 then current_id
         else                           return
         end
    if attribute = attributes[id]?
      value = attribute.effective_value
      value.nan? ? 0.0 : value.clamp(0.0, max)
    end
  end

  # Synced attribute already folds in Speed/Slowness; sprint is excluded here because
  # physics applies SPRINT_MULTIPLIER itself. Effect formula is the no-attribute fallback.
  def ground_movement_speed(base_movement_speed : Float64) : Float64
    if attribute = movement_speed_attribute
      Math.max(0.0, attribute.effective_value(excluding: SPRINT_EXCLUDED_MODIFIER_IDS))
    else
      Math.max(0.0, base_movement_speed * (1.0 + 0.2 * speed_level) * (1.0 - 0.15 * slowness_level))
    end
  end
end

enum Rosegold::Hand
  MainHand; OffHand
end
