require "../../spec_helper"

Spectator.describe Rosegold::Raytrace do
  # Unit cube at the origin.
  let(box) { Rosegold::AABBd.new(0.0, 0.0, 0.0, 1.0, 1.0, 1.0) }

  describe ".raytrace" do
    it "registers a ray that grazes an edge of the box" do
      # Eye outside on x and z, level on y; aimed straight at the (x=0,z=0) edge.
      start = Rosegold::Vec3d.new(-1.0, 0.5, -1.0)
      delta = Rosegold::Vec3d.new(2.0, 0.0, 2.0)
      result = Rosegold::Raytrace.raytrace(start, delta, [box])
      expect(result).not_to be_nil
    end

    it "registers a ray that grazes a corner of the box" do
      # Eye outside on all three axes, aimed at the (0,0,0) corner.
      start = Rosegold::Vec3d.new(-1.0, -1.0, -1.0)
      delta = Rosegold::Vec3d.new(2.0, 2.0, 2.0)
      result = Rosegold::Raytrace.raytrace(start, delta, [box])
      expect(result).not_to be_nil
    end

    it "still hits a face squarely" do
      start = Rosegold::Vec3d.new(-1.0, 0.5, 0.5)
      delta = Rosegold::Vec3d.new(2.0, 0.0, 0.0)
      result = Rosegold::Raytrace.raytrace(start, delta, [box])
      expect(result).not_to be_nil
    end

    it "still misses a box the ray never reaches" do
      start = Rosegold::Vec3d.new(-1.0, 5.0, 0.5)
      delta = Rosegold::Vec3d.new(2.0, 0.0, 0.0)
      result = Rosegold::Raytrace.raytrace(start, delta, [box])
      expect(result).to be_nil
    end

    it "ignores a block-aiming ray whose squared length is below the clip threshold" do
      start = Rosegold::Vec3d.new(-0.00005, 0.5, 0.5)
      delta = Rosegold::Vec3d.new(0.0001, 0.0, 0.0)
      expect(Rosegold::Raytrace.raytrace(start, delta, [box])).to be_nil
    end

    it "still blocks movement starting flush with a face" do
      start = Rosegold::Vec3d.new(0.0, 0.5, 0.5)
      delta = Rosegold::Vec3d.new(0.5, 0.0, 0.0)
      expect(Rosegold::Raytrace.raytrace(start, delta, [box], strict: true).try(&.face)).to eq(BlockFace::West)
    end
  end
end

Spectator.describe "Rosegold::Raytrace multi-box outlines" do
  def outline_boxes(name : String) : Array(Rosegold::AABBd)
    mcdata = Rosegold::MCData.for(Rosegold::Client::LATEST_PROTOCOL)
    state = mcdata.block_state_names.index(name) || raise "missing #{name}"
    mcdata.block_state_outline_shapes[state].map(&.to_f64)
  end

  def stair_boxes(facing : String, half : String) : Array(Rosegold::AABBd)
    outline_boxes("oak_stairs[facing=#{facing}, half=#{half}, shape=straight, waterlogged=false]")
  end

  def box(*bounds : Float64) : Rosegold::AABBd
    Rosegold::AABBd.new(*bounds)
  end

  def face_of(start : Tuple(Float64, Float64, Float64), delta : Tuple(Float64, Float64, Float64), boxes : Array(Rosegold::AABBd))
    Rosegold::Raytrace.raytrace(Rosegold::Vec3d.new(*start), Rosegold::Vec3d.new(*delta), boxes).try(&.face)
  end

  it "treats a face covered by two adjoining boxes as internal" do
    boxes = outline_boxes("cobblestone_wall[east=tall, north=none, south=low, up=false, waterlogged=true, west=none]")
    [0.0, 1e-7, -1e-7].each do |offset|
      expect(face_of({0.4375, 0.875 + offset, -0.18755}, {0.5, 0.0, 1.0}, boxes)).to eq(BlockFace::North)
    end
  end

  it "enters the top of a stair along a shallow ray instead of the seam" do
    expect(face_of({0.5, 1 + 1/65536, 0.75}, {0.0, -1/4096, -4.0}, stair_boxes("north", "top"))).to eq(BlockFace::Top)
  end

  it "prefers a real shallow entry over a grazing face" do
    expect(face_of({-0.000001, 1.00009, 0.5}, {0.0002, -0.01, 4.0}, [box(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)])).to eq(BlockFace::Top)
  end

  it "looks past a slab edge on the start plane" do
    slab = box(0.0, 0.0, 0.0, 1.0, 0.5, 1.0)
    target = box(0.0, 0.0, 2.0, 1.0, 1.0, 3.0)
    start = {0.0, 0.5, 0.25}
    delta = {0.0002, 0.0, 4.0}
    expect(face_of(start, delta, [slab])).to be_nil
    expect(face_of(start, delta, [slab, target])).to eq(BlockFace::North)
  end

  it "misses a top north outer-left stair just below its step" do
    boxes = [box(0.0, 0.0, 0.0, 0.5, 1.0, 0.5), box(0.0, 0.5, 0.5, 1.0, 1.0, 1.0), box(0.5, 0.5, 0.0, 1.0, 1.0, 0.5)]
    expect(face_of({1.000005, 0.49995, 0.75}, {-0.00019916294, 0.0, -4.5}, boxes)).to be_nil
  end

  it "does not treat a face across a narrow air gap as covered" do
    boxes = [box(0.0, 0.0, 0.0, 0.4999995, 1.0, 1.0), box(0.5, 0.0, 0.0, 1.0, 1.0, 1.0)]
    expect(face_of({0.49999952, 0.5, 0.1}, {0.00032, 0.0, 4.0}, boxes)).to eq(BlockFace::West)
    expect(face_of({0.25, 0.0000002, 0.5}, {1.0, 0.0, 0.0}, [box(0.0, 0.0000005, 0.0, 0.5, 1.0, 1.0), box(0.5, 0.0, 0.0, 1.0, 1.0, 1.0)])).to eq(BlockFace::West)
    slit = [box(0.0, 0.0, 0.0, 0.5, 0.49999991, 1.0), box(0.0, 0.50000009, 0.0, 0.5, 1.0, 1.0), box(0.5, 0.0, 0.0, 1.0, 1.0, 1.0)]
    expect(face_of({0.25, 0.5, 0.5}, {1.0, 0.0, 0.0}, slit)).to eq(BlockFace::West)
  end

  it "reports the outer west face when a ray grazes the seam of a top north stair" do
    boxes = stair_boxes("north", "top")
    expect(boxes.size).to be > 1
    # From above and to the north-west; crosses the internal z=0.5 seam plane
    # 5e-5 west of the block, inside the grazing tolerance.
    target = Rosegold::Vec3d.new(0.0, 0.75, 0.5)
    start = Rosegold::Vec3d.new(-1.0, 1.95, 0.3)
    delta = (target - start) * 2.0
    start = start + Rosegold::Vec3d.new(-5e-5, 0.0, 0.0)
    result = Rosegold::Raytrace.raytrace(start, delta, boxes)
    expect(result.try(&.face)).to eq(BlockFace::West)
    expect(result.try(&.intercept.x)).to eq(0.0)
  end

  it "reports the outer face for rays grazing any full-height stair seam" do
    outward = {
      BlockFace::West => Rosegold::Vec3d.new(-1.0, 0.0, 0.0), BlockFace::East => Rosegold::Vec3d.new(1.0, 0.0, 0.0),
      BlockFace::North => Rosegold::Vec3d.new(0.0, 0.0, -1.0), BlockFace::South => Rosegold::Vec3d.new(0.0, 0.0, 1.0),
    }
    %w(north south east west).each do |facing|
      %w(top bottom).each do |half|
        boxes = stair_boxes(facing, half)
        outward.each do |face, normal|
          next unless half == "top" || face.to_s.downcase == facing
          [0.55, 0.75, 0.95].each do |y|
            target = Rosegold::Vec3d.new(0.5, y, 0.5) + normal * 0.5
            [-0.3, 0.3].each do |side|
              lateral = Rosegold::Vec3d.new(normal.z, 0.0, normal.x) * side
              eye = target + normal + lateral + Rosegold::Vec3d.new(0.0, 1.2, 0.0)
              (-9..9).each do |k|
                start = eye + normal * (k * 1e-5)
                result = Rosegold::Raytrace.raytrace(start, (target - eye) * 2.0, boxes)
                expect(result.try(&.face)).to eq(face)
              end
            end
          end
        end
      end
    end
  end
end
