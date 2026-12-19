require "../spec_helper"

Spectator.describe "Minecraft 26.4 game data" do
  it "receives a new item and block state without a known-packet fallback" do
    protocol = {"26.4" => 778_u32, "26.4.1" => 779_u32}[ENV["MC_VERSION"]? || ""]?
    skip "Requires Minecraft 26.4 or 26.4.1 (set MC_VERSION)" unless protocol

    connection = client
    parse_failures = [] of {String, UInt32}
    connection.on(Rosegold::Clientbound::RawPacket) do |packet|
      state = connection.current_protocol_state
      if state.get_clientbound_packet(packet.packet_id, connection.protocol_version)
        parse_failures << {state.name, packet.packet_id}
      end
    end

    connection.join_game do |connected|
      expect(connected.protocol_version).to eq(protocol)
      bot = Rosegold::Bot.new(connected)
      admin.setup_arena
      admin.tp 0, -60, 0
      admin.clear
      admin.give "ice_ball", 4
      admin.setblock 2, -60, 0, "brittle_ice"

      deadline = Time.instant + 5.seconds
      until bot.inventory.count("ice_ball") == 4 &&
            connected.dimension_for_test.block_state(2, -60, 0).try { |state| Rosegold::Block.from_block_state_id(state).id_str == "brittle_ice" }
        raise "26.4 item or block did not reach the client" if Time.instant >= deadline
        bot.wait_tick
      end

      expect(bot.inventory.pick("ice_ball")).to be_true
      expect(bot.inventory.main_hand.name).to eq("ice_ball")
      expect(parse_failures).to be_empty
    end
  end
end
