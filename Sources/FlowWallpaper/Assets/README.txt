Textures used by the Sea Floor wallpaper.

sand_diff.jpg, sand_nor.jpg: "Sand 03" from Poly Haven (polyhaven.com/a/sand_03), CC0.

rock0..3 (.mesh, _diff.jpg, _nor.jpg): "Moon Rock 02, 03, 04, 06" from Poly Haven (polyhaven.com/a/moon_rock_02 ...), CC0,
converted from their glTF files with convert_rocks.py.

coral0..5 (.mesh, _far.mesh, _diff.jpg, _nor.jpg): 3D scans of coral skeletons from the Smithsonian National Museum of
Natural History, Invertebrate Zoology (3d.si.edu), Smithsonian Open Access, CC0: Acropora cervicornis (staghorn),
Diploria labyrinthiformis USNM 74947 (brain), Pocillopora meandrina USNM 89696 (cauliflower), Agaricia lamarcki (lettuce),
Porites compressa fragilis (finger), Meandrina meandrites USNM 1174917 (maze). Converted from their GLB downloads with
convert_corals.py (which needs glb.py, numpy, Pillow and meshoptimizer).

coral6..9 (.mesh, _far.mesh, _tiny.mesh): the soft animals (sea anemone, bubble coral, toadstool leather coral, tree
soft coral). Not scans: made by make_soft.py (numpy, scipy, scikit-image, meshoptimizer), no pictures.
The lighter _far and _tiny versions of the scans come from make_lods.py.

plant0 .. plant7 (.mesh, _far, _tiny, _speck): the Sea Floor's plants, made by make_plants.py (needs numpy only):
turtle grass, neptune grass, feather seaweed, sargassum, a red seaweed, cactus seaweed, peacock's tail, giant kelp.
fish0.mesh: the neon tetra, made by make_fish.py (numpy only); its colours are painted by the shader.
reef1 .. reef7 (.mesh): the reef fish, made by make_reef.py (numpy only), painted by the shader too: blue tang, clownfish,
yellow tang, powder blue tang, regal angelfish, bicolor angelfish, raccoon butterflyfish.
reef8.mesh: the hunter, a great barracuda, from make_reef.py too (its kind inside the mesh is 9: 8 is the tackle's).
Run it as: python make_plants.py <this folder>. It prints each plant's height, which SeabedScene.plantHeights repeats.
tackle0 .. tackle3 (.mesh): the fishing tackle (bobber, line, hook with its shot, worm), made by make_tackle.py (numpy only).
seahorse0.mesh: the sea horse, made by make_seahorse.py (our own).
plant7.stipes: the kelp's stipes' and blades' middle lines, written by make_plants.py with plant7.mesh (for SeaHorses.swift).
crab0.mesh: the crab, made by make_crab.py (numpy only), painted by the shader too (its kind inside the mesh is 10).
