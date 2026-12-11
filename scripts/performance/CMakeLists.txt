# Configure from the parent project's tests with -Dvideo-pipeline-benchmark=ON.
add_executable(BenchmarkVideoPipeline BenchmarkVideoPipeline.cpp)
target_include_directories(BenchmarkVideoPipeline PRIVATE "${CMAKE_SOURCE_DIR}/src/mumble")
target_link_libraries(BenchmarkVideoPipeline PRIVATE mumble_client_lib ${CMAKE_DL_LIBS})

add_library(video_allocations SHARED allocations.c)
target_include_directories(video_allocations SYSTEM PRIVATE
	$<TARGET_PROPERTY:mumble_client_lib,INTERFACE_INCLUDE_DIRECTORIES>
)
target_link_libraries(video_allocations PRIVATE ${CMAKE_DL_LIBS})
