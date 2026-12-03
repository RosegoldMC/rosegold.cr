require "./versions"
require "socket"
require "../minecraft/io"
require "../minecraft/auth"
require "./control/*"
require "./models/*"
require "./packets/*"
require "./events/*"
require "./world/*"
require "./inventory/*"
require "./chat_manager"

# Holds world state (player, chunks, etc.)
# and control state (physics, open window, etc.).
# Can be reconnected.
class Rosegold::Client < Rosegold::EventEmitter
  SUPPORTED_PROTOCOLS = {% begin %}{ {% for p in Rosegold::ENABLED_PROTOCOLS.keys.sort %}{{p}}_u32,{% end %} }{% end %}
  LATEST_PROTOCOL     = {% begin %}
    {% stable = Rosegold::ENABLED_PROTOCOLS.keys.select { |protocol| protocol < 1073741824 } %}
    {{ (stable.empty? ? Rosegold::ENABLED_PROTOCOLS.keys : stable).sort.last }}_u32
  {% end %}

  # TODO: @@protocol_version is global state shared across all Client instances.
  # This prevents connecting to servers with different protocol versions concurrently.
  # To fix, protocol_version should become an instance variable set during handshake.
  # Explicit type: LATEST_PROTOCOL is a macro-generated constant, so class var
  # inference can't prove UInt32 here and would otherwise widen to UInt32?.
  @@protocol_version : UInt32 = LATEST_PROTOCOL
  class_getter protocol_version
  class_getter? protocol_version_explicit = false

  def self.protocol_version=(version : UInt32)
    unless SUPPORTED_PROTOCOLS.includes?(version)
      raise ArgumentError.new("Unsupported protocol version #{version}. Supported: #{SUPPORTED_PROTOCOLS.join(", ")}")
    end
    @@protocol_version = version
    @@protocol_version_explicit = true
  end

  protected def self.detected_protocol_version=(version : UInt32)
    @@protocol_version = version
  end

  def self.reset_protocol_version!
    @@protocol_version = LATEST_PROTOCOL
    @@protocol_version_explicit = false
  end

  property host : String, port : Int32
  property current_protocol_state : ProtocolState = ProtocolState::HANDSHAKING

  getter authentication_failure : Minecraft::AuthenticationError?
  getter? authentication_cache_reused = false
  getter successful_auth_phases = [] of String
  property configuration_commands_payload : Bytes? = nil
  property pending_login_compression : UInt32?
  property pending_login_encryption : Tuple(Bytes, Bytes, Bytes, Bytes)?

  def apply_login_options(options : UInt8, acknowledgement : Serverbound::Packet)
    session = connection
    raise IO::Error.new("Unknown login connection options #{options}") unless options & ~3_u8 == 0
    compression = if options & 2_u8 != 0
                    pending_login_compression || raise IO::Error.new("Login compression threshold was not provided")
                  end
    encryption = if options & 1_u8 != 0
                   pending_login_encryption || raise IO::Error.new("Login encryption keys were not provided")
                 end
    session.apply_login_options(acknowledgement, compression, encryption)
    @pending_login_compression = nil if compression
    @pending_login_encryption = nil if encryption
  rescue error : IO::Error
    session.try &.disconnect(error.message || "Login connection options failed")
    raise error
  end

  delegate disconnect, to: connection

  # Engine accessors stay protected; Bot#world exposes the current dimension.
  protected property \
    connection : Connection::Client?,
    dimension : Dimension = Dimension.new,
    physics : Physics,
    interactions : Interactions,
    enchantment_workflow : EnchantmentWorkflow

  # Transport-independent owner of gameplay input for a human controller.
  getter manual_control : ManualControl
  # Opt-in operator takeover of a running script.
  getter intervention : Intervention
  # :nodoc:
  getter inventory_dispatch = InventoryDispatch.new

  property \
    player : Player = Player.new,
    access_token : String = "",
    player_inventory : PlayerInventory,
    inventory_menu : PlayerMenu,
    container_menu : Menu,
    chat_manager : ChatManager,
    player_list : Hash(UUID, PlayerList::Entry) = Hash(UUID, PlayerList::Entry).new,
    offline : NamedTuple(uuid: String, username: String)? = nil,
    sequence_counter : Int32 = 0,
    pending_block_operations : Hash(Int32, BlockOperation) = Hash(Int32, BlockOperation).new,
    chunk_batch_start_time : Time? = nil,
    chunk_batch_samples : Array(ChunkBatchSample) = Array(ChunkBatchSample).new,
    tick_rate : Float32 = 20.0_f32,
    ticking_frozen : Bool = false,
    pending_tick_steps : UInt32 = 0_u32,
    cookies : Hash(String, Bytes) = Hash(String, Bytes).new,
    registries : Hash(String, Clientbound::RegistryData) = Hash(String, Clientbound::RegistryData).new,
    known_packs : Array(NamedTuple(namespace: String, id: String, version: String)) = [] of NamedTuple(namespace: String, id: String, version: String),
    post_effects : Array(String) = [] of String,
    tags : Clientbound::UpdateTags? = nil,
    ticker_done : Channel(Nil) = Channel(Nil).new(1),
    recipe_registry : RecipeRegistry = RecipeRegistry.new

  # A headless client cannot apply a resource pack, so decline unless a caller
  # deliberately opts into the compatibility-only :loaded acknowledgement.
  property resource_pack_response : Symbol = :decline

  @item_cooldowns = ItemCooldowns.new
  @boss_bars = Hash(UUID, BossBarState).new
  @boss_bars_mutex = Mutex.new
  @reader_fiber : Fiber?
  @ticker_fiber : Fiber?

  def protocol_version
    Client.protocol_version
  end

  def next_sequence : Int32
    @sequence_counter += 1
  end

  # Live inputs for break speed, read on demand so equipment, water and tag
  # updates apply. Enchantment names are registry names without "minecraft:".
  def mining_context
    {
      submerged:     dimension.eye_in_water?(player.eyes),
      aqua_affinity: !!inventory_menu.helmet.enchantments["aqua_affinity"]?,
      block_tags:    tags.try(&.tag_types.find { |tag_type| tag_type[:type] == "minecraft:block" }).try(&.[:tags]),
    }
  end

  # Drops predicted mining state tied to the current world or connection. The
  # sequence counter keeps increasing so stale acknowledgements cannot match.
  def reset_mining_session
    physics.clear_pending_velocity
    dimension.clear_mining_predictions
    pending_block_operations.clear
    manual_control.reset
    intervention.reset
    inventory_menu.invalidate_content
    container_menu.invalidate_content unless container_menu.same?(inventory_menu)
    interactions.reset_mining
    interactions.reset_use
    @item_cooldowns = ItemCooldowns.new
  end

  def record_item_cooldown(group : String, duration : Int32) : Nil
    @item_cooldowns.record(group, duration)
  end

  protected def item_on_cooldown?(slot : Slot) : Bool
    @item_cooldowns.active?(slot)
  end

  def sync_using_item(hand : Hand?) : Nil
    interactions.sync_using_item(hand)
  end

  def acknowledge_use(sequence : Int32) : Nil
    interactions.acknowledge_use(sequence)
  end

  def add_chunk_batch_sample(millis_per_chunk : Float64, batch_size : Int32)
    # Add new sample
    @chunk_batch_samples << ChunkBatchSample.new(millis_per_chunk, batch_size)

    # Keep only the latest 15 samples (as per Notchian client)
    if @chunk_batch_samples.size > 15
      @chunk_batch_samples.shift
    end
  end

  # Update client ticking state from server
  def update_ticking_state(new_tick_rate : Float32, frozen : Bool)
    old_rate = @tick_rate
    old_frozen = @ticking_frozen

    @tick_rate = new_tick_rate
    @ticking_frozen = frozen

    Log.debug { "Ticking state updated: rate #{old_rate} -> #{new_tick_rate}, frozen #{old_frozen} -> #{frozen}" }
  end

  # Add tick steps when ticking is frozen
  def add_tick_steps(steps : UInt32)
    return unless @ticking_frozen

    @pending_tick_steps += steps
    Log.debug { "Added #{steps} tick steps, total pending: #{@pending_tick_steps}" }
  end

  def store_cookie(identifier : String, data : Bytes)
    @cookies[identifier] = data
    Log.debug { "Stored cookie: #{identifier} (#{data.size} bytes)" }
  end

  def get_cookie(identifier : String) : Bytes?
    @cookies[identifier]?
  end

  def clear_cookies
    @cookies.clear
    Log.debug { "Cleared all cookies" }
  end

  def wait_ticks(ticks : Int32)
    ticks.times do
      wait_tick
    end
  end

  def wait_tick(timeout : Time::Span = 1.second)
    wait_for Event::Tick, timeout: timeout
  end

  # Calculate tick interval based on current tick rate
  # Vanilla client never ticks faster than 20 TPS (Minecraft.java:getTickTargetMillis)
  def tick_interval : Time::Span
    rate = @tick_rate > 0 ? @tick_rate : 20.0_f32
    millis_per_tick = (1000.0 / rate).to_i
    {millis_per_tick.milliseconds, 50.milliseconds}.max
  end

  def average_millis_per_chunk : Float64
    return 0.0 if @chunk_batch_samples.empty?

    total = @chunk_batch_samples.sum(&.millis_per_chunk)
    total / @chunk_batch_samples.size
  end

  def initialize(@host : String, @port : Int32 = 25565, @offline : NamedTuple(uuid: String, username: String)? = nil)
    if host.includes? ":"
      @host, port_str = host.split ":"
      @port = port_str.to_i
    end
    @physics = uninitialized Physics
    @interactions = uninitialized Interactions
    @manual_control = uninitialized ManualControl
    @intervention = uninitialized Intervention
    @enchantment_workflow = uninitialized EnchantmentWorkflow
    @player_inventory = uninitialized PlayerInventory
    @inventory_menu = uninitialized PlayerMenu
    @container_menu = uninitialized Menu
    @chat_manager = uninitialized ChatManager
    @physics = Physics.new self
    @interactions = Interactions.new self
    @manual_control = ManualControl.new self
    @intervention = Intervention.new self
    @enchantment_workflow = EnchantmentWorkflow.new self
    @player_inventory = PlayerInventory.new
    @inventory_menu = PlayerMenu.new self
    @container_menu = @inventory_menu
    @chat_manager = ChatManager.new self
    on Event::Disconnected do |_event|
      # Shared emitter: a late event from a replaced connection must not reset the live one.
      next unless @connection.try(&.closed?)
      @configuration_commands_payload = nil
      @pending_login_compression = nil
      @pending_login_encryption = nil
      clear_boss_bars
      retired = end_play_session
      physics.handle_disconnect
      announce_retired retired
    end
  end

  def connection? : Connection::Client?
    @connection
  end

  def connection : Connection::Client
    conn = @connection
    raise NotConnected.new "Client was never connected" unless conn
    raise NotConnected.new "Disconnected: #{conn.close_reason}" if conn.close_reason
    conn
  end

  def connected?
    @connection.try &.open?
  end

  # Legacy method - deprecated, use set_protocol_state instead
  def state=(state)
    # No longer supported - protocol state changes should use set_protocol_state
    raise "state= is deprecated, use set_protocol_state instead"
  end

  def set_protocol_state(protocol_state : ProtocolState)
    retired = nil
    if @current_protocol_state == ProtocolState::PLAY && protocol_state == ProtocolState::CONFIGURATION
      clear_boss_bars
      retired = end_play_session
    end
    begin
      @current_protocol_state = protocol_state
      connection.protocol_state = protocol_state
    ensure
      announce_retired retired
    end
  end

  # PLAY teardown. The reset samples unresolved inventory from the departing
  # menu first; the server discards that menu with the session, so it is retired
  # locally with no CloseWindow. Returns the retired menu, which the caller
  # announces with one `ContainerClosed` only after finishing its own teardown,
  # so a listener that disconnects cannot interrupt or repeat it.
  private def end_play_session : ContainerMenu?
    departing = container_menu
    reset_mining_session
    chat_manager.reset_session
    enchantment_workflow.end_play_session
    return unless departing.is_a?(ContainerMenu) && container_menu.same?(departing)
    departing.handle_close
    departing
  end

  # Teardown runs on the packet reader or inside a disconnect, so a listener
  # failure is logged rather than stranding the reader or later handlers.
  private def announce_retired(menu : ContainerMenu?) : Nil
    emit_event Event::ContainerClosed.new(menu.menu_id.to_u32) if menu
  rescue error
    Log.error(exception: error) { "ContainerClosed listener failed during PLAY teardown" }
  end

  def apply_boss_event(event : Clientbound::BossEvent)
    @boss_bars_mutex.synchronize do
      case event.action
      in .add?
        @boss_bars[event.uuid] = BossBarState.from_add(event)
      in .remove?
        @boss_bars.delete(event.uuid)
      in .update_health?, .update_title?, .update_style?, .update_flags?
        if state = @boss_bars[event.uuid]?
          @boss_bars[event.uuid] = state.apply(event)
        end
      end
    end
  end

  def boss_bar_state(uuid : UUID) : BossBarState?
    @boss_bars_mutex.synchronize { @boss_bars[uuid]? }
  end

  def boss_bar_states : Array(BossBarState)
    @boss_bars_mutex.synchronize { @boss_bars.values }
  end

  def clear_boss_bars
    @boss_bars_mutex.synchronize { @boss_bars.clear }
  end

  def spawned?
    inventory_menu && physics.running? && connected?
  end

  # Waits for the client to be fully spawned, ie. physics and inventory being ready.
  def join_game(timeout_ticks = 1200)
    connect
    until spawned?
      sleep (1.0/20).seconds
      timeout_ticks -= 1
      unless connected?
        if failure = authentication_failure
          raise failure
        end
        raise NotConnected.new "Disconnected while joining game: #{connection?.try &.close_reason}"
      end
      raise NotConnected.new "Took too long to join the game" if timeout_ticks <= 0
    end

    # Send PlayerLoaded packet to indicate client is ready to start simulating the player
    # This is sent when the "Loading terrain..." screen closes (after chunks are loaded and player is positioned)
    if protocol_version >= 769_u32 # MC 1.21.4+
      send_packet! Serverbound::PlayerLoaded.new
      Log.debug { "Sent PlayerLoaded packet - client ready for player simulation" }
    end

    start_ticker

    self
  end

  def join_game(*args, &)
    join_game(*args)
    yield self
    connection?.try &.disconnect "End of script"
    @ticker_done.receive

    self
  end

  def start_ticker
    @ticker_done = Channel(Nil).new(1)
    done = @ticker_done
    session = connection
    @ticker_fiber = spawn do
      next_tick_time = Time.instant

      loop do
        break unless session.open? && @connection == session

        next_tick_time = {next_tick_time + tick_interval, Time.instant}.max

        if Time.instant < next_tick_time
          remaining_ns = (next_tick_time - Time.instant).total_nanoseconds.to_i64

          if remaining_ns > 1_000_000
            rough_sleep_ns = remaining_ns - 500_000
            sleep Time::Span.new(nanoseconds: rough_sleep_ns)

            while Time.instant < next_tick_time
              Fiber.yield
            end
          else
            while Time.instant < next_tick_time
              Fiber.yield
            end
          end
        end

        break unless session.open? && @connection == session

        begin
          tick_frame
        rescue NotConnected
          break
        end

        drift_ms = (Time.instant - next_tick_time).total_nanoseconds / 1_000_000.0
        Log.trace { "Tick drift: #{drift_ms.round(2)}ms (rate: #{@tick_rate} TPS)" } if drift_ms.abs > 5
      end
    ensure
      done.send nil
    end
  end

  private def tick_frame : Nil
    should_tick = if @ticking_frozen
                    if @pending_tick_steps > 0
                      @pending_tick_steps -= 1
                      true
                    else
                      false
                    end
                  else
                    true
                  end

    # PLAY packets during CONFIGURATION can make proxies drop the connection.
    return unless current_protocol_state == ProtocolState::PLAY

    cooldowns = @item_cooldowns
    cooldowns.begin_frame(physics.running?)
    if should_tick
      manual_control.before_tick
      interactions.tick
      physics.tick
      manual_control.after_tick
    end
    cooldowns.advance
    return unless should_tick

    emit_event Event::Tick.new
    send_packet! Serverbound::ClientTickEnd.new
  end

  def connect
    raise NotConnected.new "Already connected" if connected?

    clear_boss_bars
    reset_mining_session
    chat_manager.reset_session

    @authentication_failure = nil
    @authentication_cache_reused = false
    @successful_auth_phases.clear
    @configuration_commands_payload = nil
    @pending_login_compression = nil
    @pending_login_encryption = nil

    # Probe before authenticating, but do not hold a socket during device login.
    probe = TCPSocket.new(host, port, connect_timeout: 5.seconds)
    probe.close

    detect_protocol_version

    authenticate!

    socket = TCPSocket.new(host, port, connect_timeout: 5.seconds)
    socket.tcp_nodelay = true
    io = Minecraft::IO::Wrap.new socket
    connection = @connection = Connection::Client.new io, ProtocolState::HANDSHAKING, protocol_version, self
    @current_protocol_state = ProtocolState::HANDSHAKING
    Log.info { "Connected to #{host}:#{port}" }

    send_packet! Serverbound::Handshake.new protocol_version, host, port, 2
    set_protocol_state(ProtocolState::LOGIN)

    queue_packet Serverbound::LoginStart.new player.username.not_nil!, player.uuid, protocol_version # ameba:disable Lint/NotNil

    start_reader connection
  rescue error
    if socket
      socket.close
      @connection.try &.disconnect("Connection failed")
    end
    raise error
  end

  def transfer_to(new_host : String, new_port : UInt32)
    Log.info { "Initiating transfer to #{new_host}:#{new_port}" }

    old_connection = @connection
    old_host = @host
    old_port = @port

    Log.debug { "Preserving #{@cookies.size} cookies for transfer" }

    old_connection.try do |conn|
      if conn.open?
        Log.debug { "Disconnecting from current server for transfer" }
        conn.disconnect("Transferring to #{new_host}:#{new_port}")
      end
    end

    @host = new_host
    @port = new_port.to_i
    @connection = nil
    @current_protocol_state = ProtocolState::HANDSHAKING

    begin
      Log.info { "Connecting to new server #{new_host}:#{new_port}" }
      connect
      Log.info { "Transfer to #{new_host}:#{new_port} completed successfully" }
    rescue e
      Log.error { "Transfer failed during connection to #{new_host}:#{new_port}: #{e.message}" }
      @host = old_host
      @port = old_port
      @connection = nil
      raise e
    end
  end

  private def authenticate!
    offline.try do |offline|
      player.uuid = UUID.new offline[:uuid]
      player.username = offline[:username]
      return
    end

    result = Minecraft::Auth.authenticate_with_cache_status(->(phase : String) { @successful_auth_phases << phase; nil })
    auth = result[:auth]
    @authentication_cache_reused = result[:reused]
    player.uuid = UUID.new auth[:uuid]
    player.username = auth[:mc_name]
    self.access_token = auth[:access_token]
  end

  private def detect_protocol_version
    if Client.protocol_version_explicit?
      Log.info { "Using explicitly set protocol version: #{protocol_version}" }
      return
    end

    if SUPPORTED_PROTOCOLS.size == 1
      Log.info { "Single-version build; using protocol #{protocol_version} without auto-detect" }
      return
    end

    status_response = status
    if protocol_info = status_response.json_response["version"]?
      if server_protocol = protocol_info["protocol"]?.try(&.as_i?)
        server_version = server_protocol.to_u32
        if SUPPORTED_PROTOCOLS.includes?(server_version)
          Client.detected_protocol_version = server_version
          Log.info { "Auto-detected server protocol version: #{server_version}" }
        else
          Client.detected_protocol_version = LATEST_PROTOCOL
          Log.warn { "Server protocol #{server_version} not supported, falling back to #{LATEST_PROTOCOL}" }
        end
      else
        Log.warn { "Could not parse protocol version from server status" }
      end
    else
      Log.warn { "Server status response missing version info" }
    end
  rescue e
    Log.warn { "Failed to detect server protocol version: #{e}" }
  end

  def status
    self.class.status host, port.to_u16
  end

  def self.status(host : String, port : UInt16 = 25565)
    socket = TCPSocket.new(host, port, connect_timeout: 5.seconds)
    socket.read_timeout = 5.seconds
    socket.tcp_nodelay = true
    io = Minecraft::IO::Wrap.new socket
    connection = Connection::Client.new io, ProtocolState::HANDSHAKING, Client.protocol_version

    connection.send_packet Serverbound::Handshake.new Client.protocol_version, host, port, 1
    connection.protocol_state = ProtocolState::STATUS

    connection.send_packet Serverbound::StatusRequest.new
    packet = connection.read_packet

    # Return the StatusResponse if it's the right type
    if packet.is_a?(Clientbound::StatusResponse)
      packet
    elsif packet.is_a? Rosegold::Clientbound::RawPacket
      Log.warn { "Received raw packet instead of StatusResponse: #{packet.bytes.inspect}" }
      Log.warn { "State: #{connection.protocol_state.name}, Protocol: #{Client.protocol_version}" }
      raise "Unexpected packet type: #{packet.class}"
    else
      raise "Unexpected packet type: #{packet.class}"
    end
  ensure
    socket.try &.close
  end

  # Send a packet to the server concurrently.
  def queue_packet(packet : Serverbound::Packet)
    spawn do
      Fiber.yield
      send_packet! packet
    rescue e : NotConnected
      Log.warn { "Not connected, not sending queued #{packet}" }
    end
  end

  # Send a packet in the current fiber. Useful for things like
  # EncryptionRequest, because it must change the IO socket only AFTER
  # a EncryptionResponse has been sent.
  def send_packet!(packet : Serverbound::Packet)
    raise NotConnected.new unless connected?
    # Mirror vanilla's Netty codec swap: a PLAY packet leaking out while we are
    # not in PLAY (e.g. a straggler queued during a server switch) makes the
    # proxy drop the connection with "internal error". Drop it instead.
    if packet.class.state == ProtocolState::PLAY && current_protocol_state != ProtocolState::PLAY
      Log.warn { "Dropping #{packet.class} send in #{current_protocol_state.name} state" }
      return
    end
    Log.trace { "[#{current_protocol_state.name}] SEND #{packet}" }
    connection.send_packet packet
  end

  # One PLAY session of one connection; a reconfiguration or reconnect ends it.
  record PlaySession, connection : Connection::Client, id : UInt64

  # The current PLAY session, or nil when disconnected or outside PLAY.
  def play_session? : PlaySession?
    return unless connected? && current_protocol_state == ProtocolState::PLAY
    conn = connection
    PlaySession.new(conn, conn.play_session)
  end

  def current_play_session?(session : PlaySession) : Bool
    conn = session.connection
    connection?.same?(conn) && conn.writable? && conn.play_session == session.id && !conn.play_ended? &&
      current_protocol_state == ProtocolState::PLAY
  end

  # The PLAY packets `send_packet_if!` accepts; none of them changes phase.
  alias GuardedPacket = Serverbound::CloseWindow | Serverbound::PlayerAction | Serverbound::HeldItemChange |
                        Serverbound::PickItemFromBlock | Serverbound::SwingArm | Serverbound::ChatCommand |
                        Serverbound::PlayerLook | Serverbound::PlayerPositionAndLook

  # Writes *packet* only if *session* (default: the current one) is still
  # current and `guard` approves, all checked under the write lock right before
  # the write; the session is checked again after the guard. Waits behind other
  # writers but never retries. Returns whether it was written; a write failure
  # disconnects and raises. *committed* runs under the write lock right after
  # the write.
  def send_packet_if!(packet : GuardedPacket, session : PlaySession? = nil, committed : (-> Nil)? = nil, &guard : -> Bool) : Bool
    raise NotConnected.new unless connected?
    return false unless session ||= play_session?

    ready = -> { current_play_session?(session) && guard.call && current_play_session?(session) }
    session.connection.send_packet(-> { packet.write }, committed || -> { }, ready).tap do |sent|
      Log.trace { "[#{current_protocol_state.name}] #{sent ? "SEND" : "DROP"} #{packet}" }
    end
  end

  private def start_reader(connection : Connection::Client) : Nil
    @reader_fiber = spawn do
      while connection.open? && @connection == connection
        read_packet
      end
    rescue error : Minecraft::AuthenticationError
      @authentication_failure = error
      connection.disconnect("Authentication failed")
    rescue e : IO::Error | NotConnected
      if connected?
        Log.warn { "Reader stopped unexpectedly: #{e}" }
      else
        Log.debug { "Reader stopped: cleanly disconnected" }
      end
    end
  end

  # Whether *fiber* is this client's packet reader or ticker. Neither may wait
  # for gameplay state that only the ticker can advance.
  def service_fiber?(fiber : Fiber = Fiber.current) : Bool
    fiber == @reader_fiber || fiber == @ticker_fiber
  end

  private def read_packet
    session = connection
    raw_packet = session.read_raw_packet

    emit_event Event::RawPacket.new raw_packet
    raise NotConnected.new unless session.open? && @connection == session

    Log.trace { "[#{current_protocol_state.name}] RECV 0x#{raw_packet[0].to_s 16}" }

    # Use protocol-aware decoding
    packet = Connection::Client.decode_clientbound_packet(
      raw_packet,
      current_protocol_state,
      protocol_version
    )

    Log.trace { "[#{current_protocol_state.name}] DCDE 0x#{raw_packet[0].to_s 16} #{packet}" }

    raise NotConnected.new unless session.open? && @connection == session
    packet.callback(self)

    emit_event packet

    packet
  end

  class NotConnected < Exception; end
end
