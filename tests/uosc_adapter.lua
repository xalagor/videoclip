local mp = require('mp')
local Toast = require('toast')

local this = {}

function this.run_tests()
    local ready_name = 'videoclip-uosc-ready-v1'
    local request_name = 'videoclip-uosc-capabilities-v1'
    local protocol = 'videoclip-uosc-notify-v1'
    local ready_handler = mp.script_messages[ready_name]
    assert(type(ready_handler) == 'function', 'uosc readiness reply listener must be registered')

    local request = mp.commandv_history[#mp.commandv_history]
    assert(request[1] == 'script-message-to' and request[2] == 'uosc' and request[3] == request_name,
        'adapter must request capabilities after installing readiness listener')

    ready_handler('1')
    local sent = Toast:show('Capturing', 'info', 2, nil, 'capture')
    assert(sent == true, 'ready adapter sends natively')
    local command = mp.commandv_history[#mp.commandv_history]
    assert(command[1] == 'script-message-to' and command[2] == 'uosc' and command[3] == protocol,
        'ready adapter routes notification through uosc')
    assert(command[4]:find('"key":"capture"', 1, true), 'notification key must be transported')

    Toast:show('Capture failed', 'error', 5, nil, 'capture')
    command = mp.commandv_history[#mp.commandv_history]
    assert(command[4]:find('"level":"error"', 1, true), 'terminal error state must retain replacement key and level')
    Toast:clear()
    command = mp.commandv_history[#mp.commandv_history]
    assert(command[1] == 'script-message-to' and command[3] == 'videoclip-uosc-clear-v1', 'clear is routed to uosc')
end

return this
