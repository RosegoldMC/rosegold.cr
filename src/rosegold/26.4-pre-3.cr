{% skip_file if flag?(:docs) %}

module Rosegold
  COMPILE_ONLY_VERSION = "26.4-pre-3"
end

require "../rosegold"

{% raise "require \"rosegold/26.4-pre-3\" must come before any require \"rosegold\"" if Rosegold::ENABLED_PROTOCOLS.size != 1 %}
