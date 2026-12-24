defmodule BotArmyFitness.MovementGuide do
  @moduledoc """
  What to do with your body, for every movement a timed session can name.

  A name is only useful to somebody who already knows the movement. Each line here is one
  instruction a person can follow while reading it off a lens: position first, then the
  action. At most 88 plain characters, which is four lines of the glass.
  """

  @how %{
    # warm-up
    "march" => "Walk on the spot. Knees to hip height, arms swinging, shoulders loose.",
    "arm_circles" => "Arms out wide. Big slow circles forward, then change to backward halfway.",
    "cat_cow" =>
      "Hands and knees. Breathe out, round your back up. Breathe in, let your belly drop.",
    "hip_hinge" =>
      "Hands on hips, soft knees. Push your bottom back, back flat, then stand tall.",
    "fast_march" => "March faster, pump your arms. You should still be able to talk.",
    "step_ups" => "Step up on a low step, stand tall, step down. Change the leading leg halfway.",
    # cool-down
    "slow_walk" => "Walk slowly. In through the nose, long breath out through the mouth.",
    "childs_pose" =>
      "Kneel, sit back on your heels, reach your arms forward, forehead down. Breathe.",
    "knee_hug" => "Lie on your back. Hug both knees to your chest and rock gently side to side.",
    # push
    "cable_chest_press" =>
      "Handles at chest height. Press forward until your arms are long. Come back slowly.",
    "floor_press" =>
      "Lie down, knees bent, weights over your chest. Lower until elbows touch, press up.",
    "dip" => "Hold yourself up on the bars. Lower until elbows are at a right angle, push up.",
    "dip_bar_push_up" =>
      "Hands on the low bars, body in one line. Chest down between them, push up.",
    "push_up" =>
      "Hands under shoulders, body in one line. Chest to the floor, push up. Knees are fine.",
    "incline_push_up" =>
      "Hands on the chair seat, body in one line. Chest to the chair, push up slowly.",
    "chair_squat" =>
      "Sit back until you touch the seat, then stand up tall. Hold the bell to make it hard.",
    "cable_fly" =>
      "Arms wide, elbows slightly bent. Bring your hands together in front, open slowly.",
    "cable_shoulder_press" =>
      "Handles at your shoulders, ribs down. Press overhead, lower slowly.",
    "overhead_press" =>
      "Weights at your shoulders, squeeze your bottom. Press overhead, lower slowly.",
    "kb_clean_press" =>
      "Bring the bell up close to your body to the shoulder. Press it overhead. Lower.",
    "cable_lateral_raise" =>
      "Arm by your side, elbow soft. Lift out to shoulder height, lower slowly.",
    "lateral_raise" =>
      "Weights by your sides, elbows soft. Lift out to shoulder height, lower slowly.",
    "cable_upright_row" =>
      "Pull the handles up your front to chest height, elbows leading. Lower slowly.",
    "kb_halo" =>
      "Hold the bell upside down at your chest. Circle it round your head, close. Swap ways.",
    "triceps_pushdown" =>
      "Elbows pinned to your sides. Push the handles down until arms are straight.",
    "cable_overhead_triceps" =>
      "Hands behind your head, elbows up. Straighten your arms, bend back slowly.",
    "dumbbell_overhead_triceps" =>
      "One weight in both hands behind your head. Straighten your arms, lower slowly.",
    # core
    "plank" => "On forearms and toes, body in one line. Squeeze your bottom. Keep breathing.",
    "cable_crunch" =>
      "Kneel, hands by your head. Curl your ribs toward your hips, come up slowly.",
    "cable_woodchop" =>
      "Pull across your body, turning your chest and hips. Arms long. Swap sides halfway.",
    "supported_knee_raise" =>
      "Forearms on the pads. Lift your knees to your chest, lower without swinging.",
    "hanging_knee_raise" =>
      "Hang from the bar. Lift your knees to your chest, lower without swinging.",
    "hanging_leg_raise" => "Hang from the bar, legs long. Lift them to hip height, lower slowly.",
    "l_sit" =>
      "Hands on the bars, arms straight. Lift your legs in front and hold. Bent knees are fine.",
    "kb_turkish_get_up" =>
      "Lie down, bell held straight up. Eyes on it. Get up slowly to standing, then reverse.",
    # pull
    "lat_pulldown" =>
      "Arms long above you. Pull your elbows down to your ribs, let it back slowly.",
    "pull_up" => "Hang, palms away. Pull your chest toward the bar, lower slowly.",
    "chin_up" => "Hang, palms toward you. Pull your chin over the bar, lower slowly.",
    "negative_pull_up" =>
      "Step up so your chin is over the bar. Lower yourself for five seconds. Repeat.",
    "scapular_pull_up" =>
      "Hang with straight arms. Pull only your shoulder blades down, then let go. Small.",
    "cable_row" =>
      "Sit or stand tall. Pull to your belly button, squeeze your shoulder blades. Slow back.",
    "one_arm_row" =>
      "One hand on a support, back flat. Pull the weight to your hip. Swap sides halfway.",
    "kb_row" => "Hinge forward, back flat. Pull the bell to your hip. Swap sides halfway.",
    "inverted_row" =>
      "Hang under the low bar, body in one line. Pull your chest to it, lower slowly.",
    "cable_face_pull" =>
      "Pull toward your forehead, elbows high and wide. Pause, let it back slowly.",
    "cable_reverse_fly" =>
      "Arms in front, elbows soft. Open them wide, squeeze your shoulder blades.",
    "rear_delt_fly" =>
      "Hinge forward, back flat. Lift the weights out to the sides, lower slowly.",
    "cable_curl" =>
      "Elbows pinned to your sides, palms up. Curl to your shoulders, lower slowly.",
    "dumbbell_curl" =>
      "Elbows pinned to your sides, palms up. Curl to your shoulders, lower slowly.",
    "hammer_curl" => "Thumbs up, elbows pinned to your sides. Curl up, lower slowly.",
    "reverse_curl" => "Palms down, elbows pinned to your sides. Curl up, lower slowly.",
    "cable_shrug" => "Arms long. Lift your shoulders to your ears, pause, lower slowly.",
    "dumbbell_shrug" =>
      "Weights by your sides. Lift your shoulders to your ears, pause, lower slowly.",
    "dead_hang" =>
      "Hang from the bar with straight arms. Breathe. Step down when your grip goes.",
    "floor_angels" =>
      "Lie on your belly, forehead down. Lift your arms, sweep them to overhead and back.",
    "kb_curl" => "Hold the sides of the handle, elbows at your ribs. Curl up, lower slowly.",
    "kb_suitcase_carry" =>
      "Bell in one hand like a suitcase. Walk tall, do not lean. Swap hands halfway.",
    # legs
    "goblet_squat" =>
      "Hold the weight at your chest. Sit down between your knees, heels down, stand up.",
    "split_squat" =>
      "One foot forward, one back. Drop your back knee straight down, push up. Swap halfway.",
    "bulgarian_split_squat" =>
      "Back foot on a bench or chair. Bend your front knee, push back up. Swap halfway.",
    "reverse_lunge" =>
      "Step one foot back, lower the back knee, push back to standing. Alternate legs.",
    "kb_romanian_deadlift" =>
      "Bell in front, soft knees. Push your hips back, flat back, then stand tall.",
    "cable_pull_through" =>
      "Face away, handles between your legs. Hinge back, then drive your hips forward.",
    "kb_swing" =>
      "Hinge and hike the bell back. Snap your hips so it floats to chest height. Flat back.",
    "cable_glute_kickback" =>
      "Hold on to something. Press one leg back, squeeze, return slowly. Swap halfway.",
    "calf_raise" => "Stand tall. Rise onto your toes, pause, lower slowly.",
    "glute_bridge" => "Lie down, knees bent, feet flat. Lift your hips, squeeze, lower slowly."
  }

  # The names of the blocks at either end of a session. They are movements, but they are not
  # in the gym's menu: nobody logs a set of marching, and a picker with "Cat-cow" in it
  # would be offering a warm-up as a strength movement. The words still live here, beside
  # their `how`, because a name and its instruction are one fact about one movement.
  @names %{
    "march" => "March in place",
    "arm_circles" => "Arm circles",
    "cat_cow" => "Cat-cow",
    "hip_hinge" => "Hip hinges",
    "fast_march" => "Fast march",
    "slow_walk" => "Slow walk",
    "childs_pose" => "Child pose",
    "knee_hug" => "Knee hug"
  }

  @doc "How to do a movement, or `nil` for one nobody has described."
  def how(value), do: Map.get(@how, value)

  @doc """
  The words a person reads for a movement, or `nil` for one this guide does not name.

  Only the end blocks are named here; a strength movement's name is the gym's
  (`ExerciseCatalog.label/1`), and asking this module for one answers `nil` rather than a
  second spelling of the same movement.
  """
  def name(value), do: Map.get(@names, value)

  def described, do: Map.keys(@how)
end
