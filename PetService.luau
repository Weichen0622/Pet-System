-- Connected Discord-GitHub
--!strict
local ServerStorage = game:GetService("ServerStorage") -- Gets ServerStorage to access pet models stored on the server.
local RunService = game:GetService("RunService") -- Gets RunService to update pets' movement and position every frame.
local Players = game:GetService("Players") -- Gets Players to detect when a player leaves, which is used to remove their pet models.

-- Formation
local PET_SPACING = 4 -- Horizontal distance between each pet. Larger = wider spread.
local BEHIND_DISTANCE = 4 -- Sets the base distance of the pet formation behind the player.
local CURVE_DEPTH = 1.5 -- Controls how deep the pet formation curves, pets farther from the center sit closer to the player.
local HEIGHT_OFFSET = 1 -- Controls the vertical offset of the pets.

-- Movement
local FOLLOW_SMOOTHING = 5 -- Controls how quickly the pets move toward their target positions.
local BOB_FREQUENCY = 2 -- Controls how fast the pets move up and down.
local BOB_AMPLITUDE = 0.5 -- Controls how far the pets move up and down when bobbing.
local TELEPORT_DISTANCE = 50  -- Sets the distance beyond which a pet teleports to its target position.
local MIN_MOVE_DISTANCE = 0.01 -- Sets the minimum movement magnitude required to update the pet's facing direction.

-- Attack
local MIN_DIRECTION_MAGNITUDE = 0.001 -- Sets the minimum magnitude required for a valid direction vector.
local ATTACK_DISTANCE = 5 -- Sets the distance between pet and breakable when attacking.
local ATTACK_RANGE_TOLERANCE = 0.2 -- Adds a small margin to the attack range to allow for slight distance differences.
local DAMAGE_INTERVAL = 0.5 -- Sets the time interval between each attack to prevent pets from attacking too frequently.
local ATTACK_DAMAGE = 1 -- Sets how much damage the pet deals with each attack.

local MAX_EQUIPPED_PETS = 3 -- Sets the maximum number of pets that a player can equip.

local PetModels = ServerStorage.PetModels -- Gets the folder containing all the pet models, which will be used when creating pet models for players.
local Breakables = workspace.Breakables -- Gets the folder containing all the breakables in the game.
local DetectArea = workspace.DetectArea -- Gets the area to detect whether a player is in the pet auto attack zone.

local PetService = {} -- Creates a table to store the functions of the PetService module.
local Pet = {} -- Creates a table to store the methods shared by all Pet instances.

-- Sets Pet as the __index table so instances can access methods defined in Pet.
-- When a Pet instance cannot find a key in itself, Luau looks up the key in the Pet table through __index.
-- This allows all Pet instances to share the same methods without storing copies of those methods.
Pet.__index = Pet

type PetState = "Following" | "Attacking" -- This type describes the possible state of a pet.

-- Defines the type of a Pet instance by combining its properties with the Pet Metatable.
-- Uses :: to tell the type checker that the empty table has the specified properties and types.
-- Uses typeof() to retrieve the type of the value returned by setmetatable(),
-- making the Pet type match the instance created by Pet.new.
export type Pet = typeof(setmetatable(
	{} :: {
		petId: number,
		petModel: Model,
		currentCFrame: CFrame,
		petState: PetState,
		target: Model?,
		owner: Player,
		damageTimer: number,
	},
	Pet
	))
type PetsById = { [number]: Pet } -- This type describes a table that stores Pet instances using their pet IDs as keys. 
type PlayerPets = { [Player]: PetsById } -- This type describes a table that stores each player's pets, with each player mapped to their PetsById table.

local equippedPets: PlayerPets = {} -- Creates a table to store the pets that are currently equipped by each player.
local ActivePets: Folder = Instance.new("Folder") -- Creates a folder for pet models that are equipped on players.
ActivePets.Parent = workspace -- Parents the folder to workspace to make it a part of the game.

function Pet.new(petId: number, petModel: Model, currentCFrame: CFrame, owner: Player): Pet -- Uses . instead of : because this function creates a new Pet instance rather than operating on an existing instance.
	local self = { -- Creates a table to store all the data of this Pet instance.
		petId = petId, -- Stores the pet ID to distinguish between different pets, including pets with the same configuration.
		petModel = petModel, -- Stores the pet model so Pet.Update can move it to the target position.
		currentCFrame = currentCFrame, -- Stores the pet's current CFrame so Pet.Update can smoothly move it toward the target position.
		petState = "Following" :: PetState, -- Sets the initial state so updatePlayerPets can determine the pet's target position.
		target = nil :: Model?, -- Initializes the target as nil, it will be set to a breakable when the pet starts attacking.
		owner = owner, -- Stores the player who owns the pet so TakeDamage can reward the correct player.
		damageTimer = 0, -- Initializes the damage timer to track the time elapsed between attacks.
	}
	setmetatable(self, Pet) -- Sets a metatable on this instance so it can access the methods defined in the Pet table.
	
	return self -- Returns the newly created Pet instance to PetService.Equip.
end

function Pet.Destroy(self: Pet): ()
	self.petModel:Destroy() -- Destroys the pet model and removes it from the game.
end

function Pet.StartAttack(self: Pet, target: Model): ()
	self.petState = "Attacking" -- Sets the pet's state to Attacking so updateAttackTriggers and updatePlayerPets can handle its attack behavior.
	self.target = target -- Stores the target so Pet.Update can move the pet toward the breakable and Pet.TryDamage can deal damage to it.
end

function Pet.StopAttack(self: Pet): ()
	self.petState = "Following" -- Sets the pet's state to Following so updateAttackTriggers can assign a new target when the player enters the pet auto attack area.
	self.target = nil -- Clears the current target since the pet is no longer attacking.
	self.damageTimer = 0 -- Resets the damage timer so the next attack starts with a full damage interval.
end

local function getFacingRotation(currentRotation: CFrame, movement: Vector3, alpha: number): CFrame
	local flatMovement = Vector3.new(movement.X, 0, movement.Z) -- Ignore vertical movement so the pet doesn't tilt up or down.
	if flatMovement.Magnitude <= MIN_MOVE_DISTANCE then -- Prevents unnecessary rotation changes and invalid direction calculations when movement is too small.
		return currentRotation -- Keeps the current rotation unchanged when the movement distance is too small.
	end
	local targetRotation: CFrame = CFrame.lookAt(Vector3.zero, flatMovement).Rotation -- Calculates the target rotation based on the movement direction.
	return currentRotation:Lerp(targetRotation, alpha) -- Smoothly interpolates between the current and target rotations.
end

-- Updates the pet's position and rotation based on the target CFrame.
-- Smoothly moves the pet when the target is nearby and teleports it when the target is too far away.
function Pet.Update(self: Pet, targetCFrame: CFrame, alpha: number): ()
	local currentCFrame: CFrame = self.currentCFrame -- Stores the current CFrame in a local variable to avoid accessing self.currentCFrame repeatedly.
	local newPosition: Vector3 = targetCFrame.Position -- Sets the target position as the default position in case the pet needs to teleport.
	local newRotation: CFrame = currentCFrame.Rotation -- Keeps the current rotation as the default rotation in case the pet needs to teleport.
	
	local distance: number = (targetCFrame.Position - currentCFrame.Position).Magnitude -- Calculates the distance between the pet and the target position.
	if distance <= TELEPORT_DISTANCE then -- Smoothly moves the pet instead of teleporting it when the distance is within the teleport range.
		newPosition = currentCFrame.Position:Lerp(targetCFrame.Position, alpha) -- Calculates the pet's new position using Lerp for smooth movement.
		newRotation = getFacingRotation(currentCFrame.Rotation, newPosition - currentCFrame.Position, alpha) -- Calculates the pet's new rotation using getFacingRotation.
	end
	
	-- Combines the new position and rotation into one CFrame so PivotTo can move the pet using both values.
	-- CFrame.new(newPosition) provides the position, while multiplying by newRotation applies the desired rotation.
	local finalCFrame: CFrame = CFrame.new(newPosition) * newRotation
	
	self.petModel:PivotTo(finalCFrame) -- Moves the pet model to the final CFrame.
	self.currentCFrame = finalCFrame -- Updates the pet's current CFrame to the final CFrame.
end

-- Checks whether the pet is able to deal damage based on its state, target distance, and damage interval.
-- If all conditions are met, it fires the target's TakeDamage event.
function Pet.TryDamage(self: Pet, delta: number): ()
	if self.petState ~= "Attacking" then return end -- Returns if the pet is not in the Attacking state.
	if self.target == nil or self.target.Parent == nil then return end -- Prevents the pet from accessing a target that no longer exists.
	local offset: Vector3 = self.target:GetPivot().Position - self.currentCFrame.Position -- Calculates the offset between the pet and the target.
	if offset.Magnitude > ATTACK_DISTANCE + ATTACK_RANGE_TOLERANCE then return end -- Allows a small distance tolerance since the pet may not reach the exact attack distance.
	self.damageTimer += delta -- Adds the elapsed time since the last frame to the damage timer.
	if self.damageTimer < DAMAGE_INTERVAL then return end -- Returns if the damage interval has not elapsed yet.
	
	self.damageTimer -= DAMAGE_INTERVAL -- Subtracts the attack interval instead of resetting the timer to preserve excess time.
	local takeDamageEvent: Instance? = self.target:FindFirstChild("TakeDamage") -- Gets the TakeDamage event from the target to handle its health and player rewards.
	if takeDamageEvent == nil or not takeDamageEvent:IsA("BindableEvent") then return end -- Checks whether the TakeDamage event exists and is a BindableEvent.
	takeDamageEvent:Fire(self.owner, ATTACK_DAMAGE) -- Fires the event to damage the breakable and reward the player if it is destroyed.
end

local function countPets(playerPets: PetsById): number
	local petCount: number = 0 -- Initializes the count before iterating through the equipped pets.
	for _ in pairs(playerPets) do -- Iterates through each entry to count the equipped pets.
		petCount += 1 -- Increases the count for each pet found.
	end
	return petCount -- Returns the total count so PetService.Equip can check the maximum equipped pet limit.
end

local function getRoot(player: Player): BasePart?
	if player.Character == nil then return nil end -- Checks whether the player's character exists.
	local root: Instance? = player.Character:FindFirstChild("HumanoidRootPart") -- Gets the player's HumanoidRootPart so its position can be used for pet movement and zone detection.
	if root == nil or not root:IsA("BasePart") then return nil end -- Returns nil if the HumanoidRootPart does not exist or is not a BasePart.
	return root -- Returns the valid HumanoidRootPart.
end

local function isPlayerInZone(player: Player): boolean
	local root = getRoot(player) -- Gets the player's HumanoidRootPart to check whether the player is inside the pet auto attack area.
	if root == nil then return false end -- Returns false if the player's HumanoidRootPart does not exist.

	local localPoint: Vector3 = DetectArea.CFrame:PointToObjectSpace(root.Position) -- Converts the player's world position into DetectArea's local space so the position can be compared with its size even when the area is rotated.
	local halfSize: Vector3 = DetectArea.Size / 2 -- Gets half of DetectArea's size because localPoint is measured from the center, so the boundary extends half the size in each direction.
	
	-- Checks all three axes to make sure the player is inside the pet auto attack area.
	return math.abs(localPoint.X) < halfSize.X
		and math.abs(localPoint.Y) < halfSize.Y
		and math.abs(localPoint.Z) < halfSize.Z
end

local function findTarget(): Model? -- Randomly selects a breakable from the Breakables folder.
	local breakables: { Instance } = Breakables:GetChildren() -- Gets all breakables in the folder so one can be randomly selected as the pet's target.
	if #breakables == 0 then return nil end -- Returns nil if there are no breakables available.
	local randNum: number = math.random(1, #breakables) -- Generates a random number between 1 and the total number of breakables.
	local randBreakable: Instance = breakables[randNum] -- Gets the randomly selected breakable from the table.
	if not randBreakable:IsA("Model") then return nil end -- Returns nil if the selected breakable is not a Model.
	return randBreakable -- Returns the randomly selected breakable.
end

local function getSortedPetIds(playerPets: PetsById): { number }
	local petIds: { number } = {} -- Creates a table to store the pet IDs from playerPets.
	for petId in pairs(playerPets) do -- Iterates through all equipped pets.
		table.insert(petIds, petId) -- Inserts each pet ID into the petIds table.
	end
	table.sort(petIds) -- pairs() has no guaranteed order, so sorting keeps each pet in the same formation slot across updates.
	return petIds -- Returns the sorted pet IDs.
end

local function getFormationOffset(index: number, totalPets: number): CFrame
	local midIndex: number = (totalPets + 1) / 2 -- Calculates the center index of the pet formation.
	local x: number = (midIndex - index) * PET_SPACING -- Calculates the pet's horizontal offset from the center.
	local z: number = BEHIND_DISTANCE - CURVE_DEPTH * math.abs(index - midIndex) -- Calculates the pet's depth offset to create a curved formation.
	return CFrame.new(x, HEIGHT_OFFSET, z) -- Returns the formation offset as a CFrame for getFollowCFrame to calculate the pet's target CFrame.
end

local function getFollowCFrame(root: BasePart, index: number, totalPets: number): CFrame
	local formationOffset: CFrame = getFormationOffset(index, totalPets) -- Calculates the pet's offset relative to the player's CFrame.
	
	-- Calculates a vertical offset using a sine wave to create a continuous bobbing motion.
	-- BOB_FREQUENCY controls the speed, index offsets each pet's phase, and BOB_AMPLITUDE controls the movement height.
	local bobOffset: number = math.sin(os.clock() * BOB_FREQUENCY + index) * BOB_AMPLITUDE
	
	return root.CFrame * formationOffset * CFrame.new(0, bobOffset, 0) -- Applies the formation offset relative to the player, then adds the bobbing offset relative to the formation position.
end

local function getAttackCFrame(pet: Pet): CFrame? -- Calculates the CFrame where the pet should stand when attacking its target.
	if pet.target == nil or pet.target.Parent == nil then return nil end -- Prevents the pet from accessing a target that no longer exists.
	local targetPosition: Vector3 = pet.target:GetPivot().Position -- Uses the target's pivot position as the reference point for calculating the attack position.
	local attackDirection: Vector3 = Vector3.xAxis -- Uses Vector3.xAxis as a fallback direction because a zero offset cannot produce a valid unit vector.
	local offset: Vector3 = pet.currentCFrame.Position - targetPosition -- Calculates the offset from the target to the pet.
	
	if offset.Magnitude >= MIN_DIRECTION_MAGNITUDE then -- Checks whether the offset is large enough to calculate a valid unit vector.
		attackDirection = offset.Unit -- Converts the offset into a unit vector so the attack distance remains consistent regardless of the original distance.
	end
	local attackCFrame: CFrame = CFrame.new(targetPosition + attackDirection * ATTACK_DISTANCE) -- Creates the CFrame at the calculated attack position.
	return attackCFrame -- Returns the calculated attack CFrame.
end

-- Updates each pet's attack state based on whether the player is inside the auto attack area.
-- Pets start attacking when the player enters the area and stop attacking when the player leaves it.
local function updateAttackTriggers(player: Player): ()
	local isInZone: boolean = isPlayerInZone(player) -- Checks the player's zone status once so the same result can be used for all equipped pets.
	
	for _, pet in pairs(equippedPets[player]) do -- Iterates through all equipped pets to update their attack states.
		if isInZone then -- Handles pets when the player is inside the pet auto attack area.
			if pet.petState ~= "Following" then continue end -- Skips pets that are already attacking to avoid assigning them a new target every frame.
			local newTarget: Model? = findTarget() -- Selects a breakable for the pet to attack.
			if newTarget == nil then continue end -- Skips this pet if no target is available.
			pet:StartAttack(newTarget) -- Changes the pet's state and stores the selected target.
		else -- Handles the pets when the player is outside the pet auto attack area.
			if pet.petState ~= "Attacking" then continue end -- Skips pets that are already following the player.
			pet:StopAttack() -- Sets the pet's state back to Following and clears its target.
		end
	end
end

-- Updates each equipped pet every frame.
-- Following pets use their formation position, while attacking pets move toward their target.
local function updatePlayerPets(player: Player, delta: number): ()
	local playerPets: PetsById? = equippedPets[player] -- Stores the player's equipped pets to avoid accessing the table repeatedly.
	if playerPets == nil then return end -- Returns if the player has no equipped pets.
	local root: BasePart? = getRoot(player) -- Gets the HumanoidRootPart as the reference for calculating the pets' follow positions.
	if root == nil then return end -- Returns if the HumanoidRootPart does not exist.
	
	local petIds: { number } = getSortedPetIds(playerPets) -- Uses sorted IDs to ensure each pet keeps the same formation index across updates.
	local totalPets: number = #petIds -- Gets the total number of equipped pets for calculating their formation positions.
	
	-- Calculates a frame-rate-independent interpolation factor for smooth movement.
	-- alpha represents the fraction of the remaining distance the pet moves toward its target each frame.
	-- The exponential formula adjusts alpha based on delta time to keep the overall movement consistent across different frame rates.
	local alpha: number = 1 - math.exp(-FOLLOW_SMOOTHING * delta)
	
	for index, petId in ipairs(petIds) do -- Iterates through all sorted pet IDs.
		local pet: Pet = playerPets[petId] -- Gets the Pet instance using its ID.
		local targetCFrame: CFrame = getFollowCFrame(root, index, totalPets) -- Uses the follow CFrame as the default target because pets usually start in the Following state.

		if pet.petState == "Attacking" then -- Overrides the follow position when the pet needs to move toward a breakable.
			local attackCFrame: CFrame? = getAttackCFrame(pet) -- Gets the CFrame where the pet should stand when attacking the target.
			if attackCFrame == nil then -- Checks whether the target is no longer available.
				pet:StopAttack() -- Stops the pet from attacking.
			else -- Uses the attack CFrame if the target is still available.
				targetCFrame = attackCFrame -- Replaces the follow CFrame so Pet.Update moves the pet toward the target instead.
			end
		end

		pet:Update(targetCFrame, alpha) -- Applies the selected target position and smoothing to move the pet.
		pet:TryDamage(delta) -- Attempts to deal damage to the target.
	end
end

-- Equips a pet for the player after checking the equipped pet limit and validating the required instances.
-- Creates a Pet instance, stores it in equippedPets, and adds its cloned model to ActivePets.
function PetService.Equip(player: Player, petId: number, petName: string): boolean
	local playerPets: PetsById = equippedPets[player] or {} -- Gets the player's existing pet table or creates a new one, which is saved only after all checks pass.
	local isEquipped: boolean = playerPets[petId] ~= nil -- Checks whether the pet is already equipped.
	if isEquipped then return false end -- Returns false if the pet is already equipped.
	if countPets(playerPets) >= MAX_EQUIPPED_PETS then return false end -- Returns false if the player has reached the maximum number of equipped pets.
	
	local petModel = PetModels:FindFirstChild(petName) -- Gets the pet model from the PetModels folder.
	if petModel == nil or not petModel:IsA("Model") then return false end -- Returns false if the pet model does not exist or is not a Model.
	local root = getRoot(player) -- Gets the player's HumanoidRootPart to use its CFrame as the pet's starting position.
	if root == nil then return false end -- Returns false if the HumanoidRootPart does not exist.
	
	local petModelCloned: Model = petModel:Clone() -- Clones the pet model so the original model in ServerStorage remains unchanged.
	playerPets[petId] = Pet.new(petId, petModelCloned, root.CFrame, player) -- Creates the Pet instance at the player's position so it can smoothly move into formation.
	equippedPets[player] = playerPets -- Stores the pet table for the player if it does not already exist.
	petModelCloned.Parent = ActivePets -- Parents the cloned pet model to ActivePets so it becomes part of the game.
	return true -- Returns true to indicate that the pet was successfully equipped.
end

function PetService.Unequip(player: Player, petId: number): boolean
	local playerPets: PetsById? = equippedPets[player] -- Stores the player's equipped pets to avoid accessing the table repeatedly.
	if playerPets == nil then return false end -- Returns false if the player has no equipped pets.
	local pet: Pet? = playerPets[petId] -- Gets the Pet instance associated with the given ID, which may not exist if the pet is not equipped.
	if pet == nil then return false end -- Returns false if the specified pet is not equipped.
	pet:Destroy() -- Removes the cloned pet model from the game when the pet is unequipped.
	playerPets[petId] = nil -- Removes the pet from the table of equipped pets.
	if next(playerPets) == nil then -- Checks whether the player has any equipped pets left.
		equippedPets[player] = nil -- Removes the player's entry from equippedPets if the table is empty.
	end
	return true -- Returns true to indicate that the pet was successfully unequipped.
end

-- Removes all equipped pets belonging to the player.
-- Destroys their models and removes the player's entry from equippedPets.
function PetService.Clear(player: Player): ()
	local playerPets: PetsById? = equippedPets[player] -- Stores the player's equipped pets to avoid accessing the table repeatedly.
	if playerPets == nil then return end -- Returns if the player has no equipped pets.
	for _, pet in pairs(playerPets) do -- Iterates through all equipped pets.
		pet:Destroy() -- Destroys the pet model.
	end
	equippedPets[player] = nil -- Removes the player's entry from equippedPets.
end

Players.PlayerRemoving:Connect(function(player: Player): () -- Runs the cleanup when a player leaves the game.
	PetService.Clear(player) -- Clears all of the player's equipped pets and stops their updates.
end)

-- Runs the pet update loop every frame.
-- Updates attack states first so updatePlayerPets can use the latest state and target when calculating pet movement and damage.
RunService.Heartbeat:Connect(function(delta: number): ()
	for player in pairs(equippedPets) do -- Iterates through all players with equipped pets.
		updateAttackTriggers(player) -- Updates the pets' attack states.
		updatePlayerPets(player, delta) -- Updates the pets' positions and rotations and handles their attack damage.
	end
end)

return PetService -- Exports the module so other scripts can use it.
