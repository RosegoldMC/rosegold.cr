require "../support/tick_simulation"

Spectator.describe "Sneak edge prevention (maybeBackOffFromEdge)" do
  let(simulation) { SpecSupport::TickSimulation.new }

  around_each do |example|
    SpecSupport::ProtocolSelection.with_protocol(Rosegold::Client::LATEST_PROTOCOL) { example.run }
  end

  before_each do
    (7..9).each do |block_x|
      (7..9).each do |block_z|
        simulation.set_block(Rosegold::Vec3i.new(block_x, 0, block_z), "stone")
      end
    end
    simulation.player.look = Rosegold::Look::EAST
    simulation.movement.keys.press(:forward)
  end

  context "without sneaking" do
    it "falls off the edge after walking past ground coverage" do
      simulation.step(30)

      expect(simulation.player.feet.x).to be > 10.3
      expect(simulation.player.feet.y).to be < 1.0
      expect(simulation.player.on_ground?).to be_false
    end
  end

  context "with sneaking" do
    before_each do
      simulation.movement.sneak
    end

    it "stays on the platform when walking toward the edge" do
      simulation.player.feet = Rosegold::Vec3d.new(9.0, 1.0, 8.5)
      simulation.step(40)

      expect(simulation.player.feet.x).to be > 10.0
      expect(simulation.player.feet.x).to be < 10.3
      expect(simulation.player.feet.y).to be_close(1.0, 1.0e-6)
      expect(simulation.player.on_ground?).to be_true
    end

    it "stays on the platform when walking diagonally toward the corner" do
      simulation.player.feet = Rosegold::Vec3d.new(9.0, 1.0, 9.0)
      simulation.movement.keys.press(:right)
      simulation.step(50)

      expect(simulation.player.feet.x).to be > 10.0
      expect(simulation.player.feet.z).to be > 10.0
      expect(simulation.player.feet.x).to be < 10.3
      expect(simulation.player.feet.z).to be < 10.3
      expect(simulation.player.feet.y).to be_close(1.0, 1.0e-6)
      expect(simulation.player.on_ground?).to be_true
    end

    it "moves freely away from the edge" do
      start = Rosegold::Vec3d.new(9.5, 1.0, 8.5)
      simulation.player.feet = start
      simulation.player.look = Rosegold::Look::WEST
      simulation.step(2)

      expect(simulation.player.feet.x).to be < start.x
      expect(simulation.player.feet.y).to be_close(1.0, 1.0e-6)
    end

    it "moves normally at the center of the platform" do
      start = simulation.player.feet
      simulation.step(3)

      expect(simulation.player.feet.x).to be > start.x
      expect(simulation.player.feet.y).to be_close(1.0, 1.0e-6)
    end
  end
end
