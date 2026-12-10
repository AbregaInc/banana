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

const galleryControls = document.querySelector("#plan-device-controls")
const galleryImage = document.querySelector("#plan-shot")
const galleryLink = document.querySelector("#plan-shot-link")
const galleryFullSize = document.querySelector("#plan-shot-full-size")
const galleryDevice = document.querySelector("#plan-device")
const galleryButtons = galleryControls.querySelectorAll("button")

for (const button of galleryButtons) {
  button.addEventListener("click", () => {
    const {device, image, width, height, alt} = button.dataset
    galleryImage.width = Number(width)
    galleryImage.height = Number(height)
    galleryImage.alt = alt
    galleryImage.src = image
    galleryLink.href = image
    galleryFullSize.href = image
    galleryDevice.textContent = device
    for (const option of galleryButtons) {
      option.setAttribute("aria-pressed", String(option === button))
    }
  })
}
galleryControls.hidden = false
