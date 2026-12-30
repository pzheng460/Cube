#include "ShellRequest.hpp"
#include <cassert>

using namespace cube;
int main() {
    ShellRequest input{"/a directory/中文", "/tmp/agent", "/usr/bin:/bin", {"-i", "id with space", "person@box"}};
    auto wire=input.pack();
    ShellRequest output;
    assert(!wire.empty() && output.unpack(wire));
    assert(output.cwd==input.cwd && output.agent==input.agent && output.path==input.path &&
           output.args==input.args);
    assert(!output.unpack({}));
    assert(!output.unpack(wire.substr(0,wire.size()-1)));
    assert(!output.unpack(wire+"extra"));
    assert(!output.unpack(std::string(ShellRequest::limit+1,'x')));
    input.cwd="not absolute";
    assert(input.pack().empty());
    input.cwd="/";
    input.args.clear();
    assert(input.pack().empty());
    input.args={"box",std::string("two\0parts",9)};
    assert(input.pack().empty());
    input.args={"box",std::string(ShellRequest::limit,'x')};
    assert(input.pack().empty());
}
