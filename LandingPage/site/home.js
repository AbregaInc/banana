const scene = document.querySelector(".scene")
const status = document.querySelector("#status")
const reply = document.querySelector(".reply")
const request = document.querySelector(".request")
const work = document.querySelector(".work .block")
const destination = document.querySelector(".work .slot + .slot")
const bridge = document.querySelector(".bridge")
const trail = bridge.querySelectorAll("path")
const traveler = document.querySelector(".traveler")
const replyTitle = document.querySelector("#reply-title")
const plannedChange = document.querySelector("#planned-change")
const send = document.querySelector("#send")
const sent = document.querySelector("#sent")
const playback = document.querySelector("#playback")
const motion = matchMedia("(prefers-reduced-motion: reduce)")
const messages = {
  start: "A new email from Noor asks to move the review.",
  read: "Banana reads Noor’s request.",
  outbound: "Banana goes to Calendar.",
  check: "Banana checks Work, Personal, and Studio. 2 PM is open.",
  return: "Banana starts a reply to Noor.",
  draft: "Banana drafts a reply with the new time.",
  approve: "You click Send.",
  sent: "Reply sent to Noor.",
  updating: "You return to Calendar to update the review.",
  moving: "You move Design review on Work to 2 PM.",
  synced: "Personal and Studio now show Busy at 2 PM."
}
let timers = []
let trip = []

function stopTrip() {
  trip.forEach(animation => animation.cancel())
  trip = []
}

function hop(from, to) {
  if (motion.matches) return
  stopTrip()
  const frame = scene.getBoundingClientRect()
  const point = element => {
    const bounds = element.getBoundingClientRect()
    return [bounds.right - frame.left - 16, bounds.top - frame.top + 9]
  }
  const [x, y] = point(from)
  const [nextX, nextY] = point(to)
  const stacked = getComputedStyle(scene).display === "block"
  const bend = stacked ? "M " + x + " " + y + " C " + (frame.width - 1) + " " + y + ", " + (frame.width - 1) + " " + nextY + ", " + nextX + " " + nextY
    : "M " + x + " " + y + " Q " + ((x + nextX) / 2) + " " + (Math.min(y, nextY) - 58) + ", " + nextX + " " + nextY
  trail.forEach(line => line.setAttribute("d", bend))
  traveler.style.offsetPath = 'path("' + bend + '")'
  trip = [
    bridge.animate({"--trail-head": [0, 1]}, {
      duration: 760, easing: "cubic-bezier(.24,.16,.53,.92)", fill: "forwards"
    }),
    bridge.animate({"--trail-erase": [0, 1.18]}, {
      delay: 230, duration: 580, easing: "linear", fill: "forwards"
    }),
    traveler.animate([
      {opacity: 0},
      {opacity: 1, offset: .08},
      {opacity: 1, offset: .86},
      {opacity: 0}
    ], {duration: 900})
  ]
  const start = document.timeline.currentTime
  trip.forEach(animation => { animation.startTime = start })
}

function show(stage) {
  scene.dataset.stage = stage
  status.textContent = messages[stage]
  const isDraft = ["draft", "approve"].includes(stage)
  const isSent = ["sent", "updating", "moving", "synced"].includes(stage)
  send.hidden = !isDraft
  sent.hidden = !isSent
  replyTitle.textContent = isDraft ? "Drafted by Banana" : "Reply sent"
  plannedChange.textContent = stage === "synced" ? "Design review moved to 2 PM."
    : isDraft ? "Proposed time: 2 PM."
    : "Confirmed for 2 PM."
}

function clearSequence() {
  timers.forEach(clearTimeout)
  timers = []
  stopTrip()
}

function finish() {
  clearSequence()
  show("synced")
  playback.textContent = "Replay"
}

function play() {
  clearSequence()
  if (motion.matches) {
    finish()
    return
  }
  show("start")
  playback.textContent = "Skip animation"
  timers = [
    setTimeout(() => show("read"), 900),
    setTimeout(() => {
      show("outbound")
      hop(request, work)
    }, 1750),
    setTimeout(() => show("check"), 2510),
    setTimeout(() => {
      show("return")
      hop(work, reply)
    }, 3600),
    setTimeout(() => show("draft"), 4360),
    setTimeout(() => show("approve"), 6400),
    setTimeout(() => show("sent"), 6950),
    setTimeout(() => {
      show("updating")
      hop(sent, destination)
    }, 7750),
    setTimeout(() => show("moving"), 8510),
    setTimeout(finish, 9560)
  ]
}

playback.addEventListener("click", () => {
  if (scene.dataset.stage === "synced") play()
  else finish()
})
motion.addEventListener("change", () => {
  if (motion.matches) finish()
  playback.hidden = motion.matches
})
playback.hidden = motion.matches
const visibility = new IntersectionObserver(entries => {
  if (!entries.some(entry => entry.isIntersecting)) return
  visibility.disconnect()
  play()
})
visibility.observe(scene)

const bookingStory = document.querySelector(".booking-story")
let bookingTimers = []
function finishBooking() {
  bookingTimers.forEach(clearTimeout)
  bookingTimers = []
  bookingStory.dataset.bookingStage = "confirmed"
}
function playBooking() {
  if (motion.matches) return
  bookingStory.dataset.bookingStage = "slots"
  bookingTimers = [
    setTimeout(() => { bookingStory.dataset.bookingStage = "chosen" }, 850),
    setTimeout(finishBooking, 1780)
  ]
}
motion.addEventListener("change", () => { if (motion.matches) finishBooking() })
const bookingVisibility = new IntersectionObserver(entries => {
  if (!entries.some(entry => entry.isIntersecting)) return
  bookingVisibility.disconnect()
  playBooking()
}, {threshold: .2})
if (!motion.matches) bookingStory.dataset.bookingStage = "slots"
bookingVisibility.observe(bookingStory)

const carousel = document.querySelector("#plan-carousel")
const planStage = carousel.querySelector(".plan-stage")
const planSlides = [...planStage.querySelectorAll(".plan-slide")]
const slideLinks = planSlides.map(slide => slide.querySelector("a"))
const planControls = carousel.querySelector("#plan-device-controls")
const deviceButtons = [...planControls.querySelectorAll("[data-device]")]
const planStatus = carousel.querySelector("#plan-carousel-status")
const stopPlanButton = carousel.querySelector("#plan-stop")
const wrapDevice = index => (index + planSlides.length) % planSlides.length
const slideTiming = {duration: 560, easing: "cubic-bezier(.36,.12,.22,1)"}
const planPositions = ["current", "next", "previous"]
const planPosition = (index, selected) => planPositions[wrapDevice(index - selected)]
const planBuffers = planSlides.map(slide => {
  const buffer = slide.cloneNode(true)
  buffer.classList.add("plan-buffer")
  buffer.inert = true
  buffer.dataset.position = "parked"
  buffer.setAttribute("aria-hidden", "true")
  buffer.querySelector("a").tabIndex = -1
  planStage.append(buffer)
  return buffer
})
let activeDevice = deviceButtons.findIndex(button => button.getAttribute("aria-pressed") === "true")
let requestedDevice = activeDevice
let activePlanMotion = []

function setPlanPositions(index) {
  planSlides.forEach((slide, i) => {
    const selected = i === index
    slide.dataset.position = planPosition(i, index)
    slide.setAttribute("aria-hidden", String(!selected))
    slideLinks[i].tabIndex = selected ? 0 : -1
    deviceButtons[i].setAttribute("aria-pressed", String(selected))
  })
}

function planFrame(position) {
  return {transform: `var(--plan-${position})`, opacity: position === "current" ? 1 : .68}
}

function requestDevice(index) {
  requestedDevice = index
  advancePlan()
}

function advancePlan() {
  if (activePlanMotion.length || requestedDevice === activeDevice) return
  const previous = activeDevice
  const wrapsLeft = requestedDevice === wrapDevice(previous + 1)
  const wrapping = wrapDevice(previous + (wrapsLeft ? -1 : 1))
  const focusOnScreenshot = planSlides[previous].contains(document.activeElement)
  activeDevice = requestedDevice
  setPlanPositions(activeDevice)
  if (autoplayStopped) planStatus.textContent = `${planSlides[activeDevice].dataset.device}, ${activeDevice + 1} of ${planSlides.length}`
  if (focusOnScreenshot) slideLinks[activeDevice].focus({preventScroll: true})
  if (motion.matches) return

  const buffer = planBuffers[wrapping]
  const leaving = planPosition(wrapping, previous)
  const exit = wrapsLeft ? "off-left" : "off-right"
  const entrance = wrapsLeft ? "off-right" : "off-left"
  buffer.dataset.position = leaving
  activePlanMotion = planSlides.map((slide, i) => slide.animate([
    planFrame(i === wrapping ? entrance : planPosition(i, previous)),
    planFrame(planPosition(i, activeDevice))
  ], slideTiming))
  const bufferMotion = buffer.animate([planFrame(leaving), planFrame(exit)], {...slideTiming, fill: "forwards"})
  activePlanMotion.push(bufferMotion)
  Promise.allSettled(activePlanMotion.map(animation => animation.finished)).then(() => {
    buffer.dataset.position = "parked"
    bufferMotion.cancel()
    activePlanMotion = []
    advancePlan()
  })
}

function stepDevice(direction) {
  requestDevice(wrapDevice(requestedDevice + direction))
}

let autoplayStopped = false
let planVisible = false
let autoplayTimer

const planAutoplayAvailable = () => !autoplayStopped && !motion.matches && planVisible && !document.hidden

function updateAutoplayControl() {
  const available = planAutoplayAvailable()
  stopPlanButton.hidden = !available && document.activeElement !== stopPlanButton
  stopPlanButton.setAttribute("aria-disabled", String(!available))
  stopPlanButton.setAttribute("aria-label", available ? "Stop carousel autoplay" : "Carousel autoplay stopped")
}

function syncPlanAutoplay() {
  clearTimeout(autoplayTimer)
  updateAutoplayControl()
  if (!planAutoplayAvailable()) return
  autoplayTimer = setTimeout(() => {
    stepDevice(1)
    syncPlanAutoplay()
  }, 5000)
}

function stopPlanAutoplay() {
  if (autoplayStopped) return
  autoplayStopped = true
  syncPlanAutoplay()
}

carousel.dataset.enhanced = ""
setPlanPositions(activeDevice)
planControls.removeAttribute("aria-hidden")
planControls.hidden = false
const planVisibility = new IntersectionObserver(([entry]) => {
  planVisible = entry.isIntersecting && entry.intersectionRatio >= .55
  syncPlanAutoplay()
}, {threshold: .55})
planVisibility.observe(planStage)
document.addEventListener("visibilitychange", syncPlanAutoplay)
carousel.addEventListener("focusin", stopPlanAutoplay)
stopPlanButton.addEventListener("blur", updateAutoplayControl)
carousel.addEventListener("pointerdown", event => {
  if (!stopPlanButton.contains(event.target)) stopPlanAutoplay()
})
carousel.addEventListener("pointermove", event => {
  if (event.pointerType === "mouse" && !stopPlanButton.contains(event.target)) {
    stopPlanAutoplay()
  }
})
carousel.addEventListener("click", stopPlanAutoplay, {capture: true})
planControls.querySelectorAll("[data-step]").forEach(button => {
  button.addEventListener("click", () => stepDevice(Number(button.dataset.step)))
})
deviceButtons.forEach((button, index) => {
  button.addEventListener("click", () => requestDevice(index))
})
carousel.addEventListener("keydown", event => {
  if (event.altKey || event.metaKey || event.ctrlKey || !["ArrowLeft", "ArrowRight"].includes(event.key)) return
  event.preventDefault()
  stopPlanAutoplay()
  stepDevice(event.key === "ArrowRight" ? 1 : -1)
})
motion.addEventListener("change", () => {
  if (motion.matches) activePlanMotion.forEach(animation => animation.cancel())
  syncPlanAutoplay()
})

let pointerStart
let lastSwipe = -Infinity
planStage.addEventListener("pointerdown", event => {
  if (event.pointerType !== "mouse") pointerStart = {id: event.pointerId, x: event.clientX, y: event.clientY}
})
planStage.addEventListener("pointercancel", () => { pointerStart = undefined })
planStage.addEventListener("pointerup", event => {
  if (pointerStart?.id !== event.pointerId) return
  const dx = event.clientX - pointerStart.x
  const dy = event.clientY - pointerStart.y
  pointerStart = undefined
  if (Math.abs(dx) < 35 || Math.abs(dx) < Math.abs(dy)) return
  lastSwipe = performance.now()
  stopPlanAutoplay()
  stepDevice(dx < 0 ? 1 : -1)
})
planStage.addEventListener("click", event => {
  if (event.detail && performance.now() - lastSwipe < 400) {
    event.preventDefault()
    return
  }
  const slide = event.target.closest(".plan-slide")
  if (slide && !slide.inert && slide.dataset.position !== "current") {
    event.preventDefault()
    requestDevice(planSlides.indexOf(slide))
  }
})

let wheelTravel = 0
let wheelStepped = false
let wheelEnd
planStage.addEventListener("wheel", event => {
  if (event.ctrlKey || Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return
  event.preventDefault()
  stopPlanAutoplay()
  clearTimeout(wheelEnd)
  wheelEnd = setTimeout(() => { wheelTravel = 0; wheelStepped = false }, 150)
  wheelTravel += event.deltaX * (event.deltaMode === 1 ? 16 : 1)
  if (!wheelStepped && Math.abs(wheelTravel) >= 40) {
    wheelStepped = true
    stepDevice(wheelTravel > 0 ? 1 : -1)
  }
}, {passive: false})
